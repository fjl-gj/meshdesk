package server

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/procutil"
)

type GitCheckpoint struct {
	Ref       string `json:"ref"`
	Hash      string `json:"hash"`
	CreatedAt string `json:"createdAt"`
	Summary   string `json:"summary"`
}

var nonRefSafeRe = regexp.MustCompile(`[^A-Za-z0-9._-]+`)

func safeCheckpointSessionKey(sessID string) string {
	k := nonRefSafeRe.ReplaceAllString(strings.TrimSpace(sessID), "_")
	if len(k) > 48 {
		k = k[:48]
	}
	if k == "" {
		k = "default"
	}
	return k
}

func runGitEnvCmd(ctx context.Context, dir string, extraEnv []string, args ...string) (string, error) {
	cctx, cancel := context.WithTimeout(ctx, 12*time.Second)
	defer cancel()
	cmd := procutil.HideWindow(exec.CommandContext(cctx, "git", args...))
	cmd.Dir = dir
	cmd.Env = append(os.Environ(), extraEnv...)
	var stdout, stderr bytes.Buffer
	cmd.Stdout = &stdout
	cmd.Stderr = &stderr
	if err := cmd.Run(); err != nil {
		msg := strings.TrimSpace(stderr.String())
		if msg == "" {
			msg = err.Error()
		}
		return stdout.String(), fmt.Errorf("%s", msg)
	}
	return stdout.String(), nil
}

// captureGitCheckpoint snapshots tracked + untracked workspace files into a hidden Git ref
// (refs/meshdesk/checkpoints/<session>/<ts>) without touching the user's branch or index.
func captureGitCheckpoint(ctx context.Context, dir, sessionID, summary string) (*GitCheckpoint, error) {
	treeHash, _, err := checkpointTrees(ctx, dir)
	if err != nil {
		return nil, err
	}
	return saveCheckpointTree(ctx, dir, sessionID, summary, treeHash)
}

// A post-turn snapshot alone cannot undo the first edit, or preserve a user's
// uncommitted changes between turns. A .git marker is also a file in worktrees.
// Once such a marker is found, never mistake a Git failure for a non-Git folder.
func gitWorkspace(dir string) bool {
	for parent := filepath.Clean(dir); ; parent = filepath.Dir(parent) {
		_, err := os.Lstat(filepath.Join(parent, ".git"))
		if !os.IsNotExist(err) {
			return true
		}
		if filepath.Dir(parent) == parent {
			return false
		}
	}
}

func (s *Server) capturePreTurnCheckpoint(ctx context.Context, sessionID, dir string) error {
	if !gitWorkspace(dir) {
		return nil
	}
	tree, _, err := checkpointTrees(ctx, dir)
	if err != nil {
		return err
	}
	// Reuse the latest snapshot only when its complete working tree matches.
	prefix := "refs/meshdesk/checkpoints/" + safeCheckpointSessionKey(sessionID) + "/"
	latest, err := runGitCmd(ctx, dir, "for-each-ref", "--sort=-refname", "--count=1", "--format=%(tree)", prefix)
	if err != nil {
		return err
	}
	if strings.TrimSpace(latest) == tree {
		return nil
	}
	_, err = saveCheckpointTree(ctx, dir, sessionID, "执行前工作区备份", tree)
	return err
}

func saveCheckpointTree(ctx context.Context, dir, sessionID, summary, treeHash string) (*GitCheckpoint, error) {
	env := []string{
		"GIT_AUTHOR_NAME=MeshDesk Checkpoint",
		"GIT_AUTHOR_EMAIL=checkpoint@meshdeskai.local",
		"GIT_COMMITTER_NAME=MeshDesk Checkpoint",
		"GIT_COMMITTER_EMAIL=checkpoint@meshdeskai.local",
	}
	msg := strings.TrimSpace(summary)
	if msg == "" {
		msg = "Turn checkpoint"
	}
	commitArgs := []string{"commit-tree", treeHash, "-m", msg}
	if headOut, herr := runGitCmd(ctx, dir, "rev-parse", "--verify", "HEAD"); herr == nil && strings.TrimSpace(headOut) != "" {
		commitArgs = []string{"commit-tree", treeHash, "-p", strings.TrimSpace(headOut), "-m", msg}
	}
	commitOut, err := runGitEnvCmd(ctx, dir, env, commitArgs...)
	if err != nil {
		return nil, err
	}
	commitHash := strings.TrimSpace(commitOut)
	now := time.Now().UTC()
	ref := fmt.Sprintf("refs/meshdesk/checkpoints/%s/%d", safeCheckpointSessionKey(sessionID), now.UnixNano())
	if _, err := runGitCmd(ctx, dir, "update-ref", ref, commitHash, ""); err != nil {
		return nil, err
	}
	shortHash := commitHash
	if len(shortHash) > 8 {
		shortHash = shortHash[:8]
	}
	return &GitCheckpoint{
		Ref:       ref,
		Hash:      shortHash,
		CreatedAt: now.Format(time.RFC3339),
		Summary:   msg,
	}, nil
}

func listGitCheckpoints(ctx context.Context, dir, sessionID string) []GitCheckpoint {
	prefix := "refs/meshdesk/checkpoints/" + safeCheckpointSessionKey(sessionID) + "/"
	// Ref names include nanoseconds, unlike the second-resolution commit date.
	out, err := runGitCmd(ctx, dir, "for-each-ref", "--sort=-refname", "--count=30",
		"--format=%(refname)\t%(objectname:short)\t%(committerdate:iso-strict)\t%(subject)", prefix)
	if err != nil {
		return []GitCheckpoint{}
	}
	res := make([]GitCheckpoint, 0)
	for _, ln := range strings.Split(strings.TrimSpace(out), "\n") {
		if strings.TrimSpace(ln) == "" {
			continue
		}
		parts := strings.SplitN(ln, "\t", 4)
		if len(parts) < 4 {
			continue
		}
		res = append(res, GitCheckpoint{
			Ref:       parts[0],
			Hash:      parts[1],
			CreatedAt: parts[2],
			Summary:   parts[3],
		})
	}
	return res
}

func (s *Server) captureSessionCheckpointAsync(sessionID, summary string) {
	if s == nil || s.store == nil || strings.TrimSpace(sessionID) == "" {
		return
	}
	dir, err := s.resolveSessionGitDir(sessionID)
	if err != nil || strings.TrimSpace(dir) == "" {
		return
	}
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	cp, err := captureGitCheckpoint(ctx, dir, sessionID, summary)
	if err != nil || cp == nil {
		return
	}
	s.emitHubEvent(HubEvent{
		Type:      "checkpoint_created",
		SessionID: sessionID,
		Title:     cp.Summary,
	})
}

func (s *Server) handleLocalSessionGitRoute(w http.ResponseWriter, r *http.Request, id, sub string) bool {
	if !strings.HasPrefix(sub, "/git/") && sub != "/checkpoints" && sub != "/checkpoints/preview" && sub != "/checkpoints/revert" && sub != "/files" {
		return false
	}
	dir, err := s.resolveSessionGitDir(id)
	if err != nil {
		writePlainJSON(w, http.StatusNotFound, map[string]string{"error": err.Error()})
		return true
	}
	switch {
	case sub == "/git/status" && r.Method == http.MethodGet:
		res := s.localGitStatus(r.Context(), id, dir)
		isWt := strings.Contains(filepath.ToSlash(dir), "/.meshdesk-worktrees/")
		writePlainJSON(w, http.StatusOK, map[string]any{
			"isGitRepo":      res.IsGitRepo,
			"branch":         res.Branch,
			"workdir":        res.Workdir,
			"files":          res.Files,
			"isWorktree":     isWt,
			"worktreeReview": res.WorktreeReview,
		})
	case sub == "/git/diff" && r.Method == http.MethodGet:
		p := r.URL.Query().Get("path")
		untracked := r.URL.Query().Get("untracked") == "1"
		diff, truncated, code, derr := reviewedGitDiff(r.Context(), dir, p, r.URL.Query().Get("version"), untracked)
		if derr != nil {
			writePlainJSON(w, code, map[string]string{"error": derr.Error()})
			return true
		}
		writePlainJSON(w, http.StatusOK, map[string]any{"path": p, "diff": diff, "truncated": truncated})
	case sub == "/git/discard" && r.Method == http.MethodPost:
		var body discardRequest
		if json.NewDecoder(r.Body).Decode(&body) != nil {
			writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid payload"})
			return true
		}
		if code, derr := s.discardSessionGit(r, true, id, dir, body); derr != nil {
			writePlainJSON(w, code, gitWriteFailure(derr))
			return true
		}
		writePlainJSON(w, http.StatusOK, collectGitStatus(r.Context(), dir))
	case sub == "/git/commit" && r.Method == http.MethodPost:
		var body commitRequest
		if json.NewDecoder(r.Body).Decode(&body) != nil {
			writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid payload"})
			return true
		}
		hash, code, cerr := s.commitSessionGit(r, true, id, dir, body)
		if cerr != nil {
			writePlainJSON(w, code, gitWriteFailure(cerr))
			return true
		}
		writePlainJSON(w, http.StatusOK, map[string]any{"ok": true, "commitHash": hash, "status": collectGitStatus(r.Context(), dir)})
	case sub == "/checkpoints" && r.Method == http.MethodGet:
		writePlainJSON(w, http.StatusOK, map[string]any{"checkpoints": listGitCheckpoints(r.Context(), dir, id)})
	case sub == "/checkpoints" && r.Method == http.MethodPost:
		var body struct {
			Summary        string        `json:"summary"`
			ExpectedTarget *promptTarget `json:"expectedTarget"`
		}
		if r.ContentLength != 0 && json.NewDecoder(r.Body).Decode(&body) != nil {
			writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid payload"})
			return true
		}
		if !s.gitTargetCurrent(r, true, id, dir, body.ExpectedTarget) {
			writePlainJSON(w, http.StatusConflict, map[string]string{"error": changedTarget})
			return true
		}
		release, err := s.reserveWorkspaceChange(id, dir, false)
		if err != nil {
			writePlainJSON(w, http.StatusConflict, map[string]string{"error": err.Error()})
			return true
		}
		cp, cerr := captureGitCheckpoint(r.Context(), dir, id, body.Summary)
		release()
		if cerr != nil {
			writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": cerr.Error()})
			return true
		}
		writePlainJSON(w, http.StatusOK, map[string]any{"ok": true, "checkpoint": cp})
	case (sub == "/checkpoints/revert" || sub == "/checkpoints/preview") && r.Method == http.MethodPost:
		var req restoreRequest
		if json.NewDecoder(r.Body).Decode(&req) != nil || !strings.HasPrefix(req.Ref, "refs/meshdesk/checkpoints/"+safeCheckpointSessionKey(id)+"/") {
			writePlainJSON(w, 400, map[string]string{"error": "请选择本会话的快照"})
			return true
		}
		if !s.gitTargetCurrent(r, true, id, dir, req.ExpectedTarget) {
			writePlainJSON(w, http.StatusConflict, map[string]string{"error": changedTarget})
			return true
		}
		if sub == "/checkpoints/preview" {
			plan, err := previewCheckpoint(r.Context(), dir, req.Ref)
			if err != nil {
				writePlainJSON(w, 400, map[string]string{"error": err.Error()})
				return true
			}
			writePlainJSON(w, 200, plan)
			return true
		}
		release, err := s.reserveRestore(id, dir)
		if err != nil {
			writePlainJSON(w, 409, map[string]string{"error": err.Error()})
			return true
		}
		defer release()
		backup, err := applyCheckpoint(r.Context(), dir, id, req)
		if err != nil {
			writePlainJSON(w, 409, map[string]string{"error": err.Error(), "backup": backup})
			return true
		}
		writePlainJSON(w, 200, map[string]any{"ok": true, "backup": backup})
	case sub == "/files" && r.Method == http.MethodGet:
		q := r.URL.Query().Get("q")
		writePlainJSON(w, http.StatusOK, map[string]any{"files": listWorkspaceFiles(dir, q, 30)})
	default:
		return false
	}
	return true
}
