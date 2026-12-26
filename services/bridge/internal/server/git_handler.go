package server

import (
	"bytes"
	"context"
	"fmt"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/procutil"
)

type GitFileChange struct {
	Path      string `json:"path"`
	Status    string `json:"status"` // M | A | D | R | ?
	Added     int    `json:"added"`
	Deleted   int    `json:"deleted"`
	Untracked bool   `json:"untracked"`
}

type GitStatusResult struct {
	IsGitRepo bool            `json:"isGitRepo"`
	Branch    string          `json:"branch"`
	Workdir   string          `json:"workdir"`
	Files     []GitFileChange `json:"files"`
}

func runGitCmd(ctx context.Context, dir string, args ...string) (string, error) {
	cctx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	cmd := procutil.HideWindow(exec.CommandContext(cctx, "git", args...))
	cmd.Dir = dir
	var stdout, stderr bytes.Buffer
	cmd.Stdout = &stdout
	cmd.Stderr = &stderr
	err := cmd.Run()
	if err != nil {
		msg := strings.TrimSpace(stderr.String())
		if msg == "" {
			msg = err.Error()
		}
		return stdout.String(), fmt.Errorf("%s", msg)
	}
	return stdout.String(), nil
}

func validateRelGitPath(rel string) (string, error) {
	clean := strings.ReplaceAll(strings.TrimSpace(rel), "\\", "/")
	clean = filepath.ToSlash(clean)
	if clean == "" || strings.HasPrefix(clean, "/") || strings.HasPrefix(clean, "-") {
		return "", fmt.Errorf("invalid relative path")
	}
	if strings.Contains(clean, "..") || strings.Contains(clean, "\x00") {
		return "", fmt.Errorf("path traversal rejected")
	}
	return clean, nil
}

func collectGitStatus(ctx context.Context, dir string) GitStatusResult {
	res := GitStatusResult{Workdir: dir, Files: []GitFileChange{}}
	if strings.TrimSpace(dir) == "" {
		return res
	}
	if _, err := runGitCmd(ctx, dir, "rev-parse", "--is-inside-work-tree"); err != nil {
		return res
	}
	res.IsGitRepo = true
	if br, err := runGitCmd(ctx, dir, "rev-parse", "--abbrev-ref", "HEAD"); err == nil {
		res.Branch = strings.TrimSpace(br)
	}

	// Collect per-file added/deleted line counts for tracked changes (staged + unstaged).
	stats := make(map[string][2]int)
	for _, args := range [][]string{
		{"diff", "--relative", "--numstat", "--", "."},
		{"diff", "--cached", "--relative", "--numstat", "--", "."},
	} {
		out, _ := runGitCmd(ctx, dir, args...)
		for _, ln := range strings.Split(out, "\n") {
			parts := strings.Split(ln, "\t")
			if len(parts) < 3 {
				continue
			}
			a, _ := strconv.Atoi(parts[0])
			d, _ := strconv.Atoi(parts[1])
			p := filepath.ToSlash(strings.TrimSpace(parts[2]))
			cur := stats[p]
			stats[p] = [2]int{cur[0] + a, cur[1] + d}
		}
	}

	prefix, err := runGitCmd(ctx, dir, "rev-parse", "--show-prefix")
	if err != nil {
		return res
	}
	prefix = strings.TrimRight(prefix, "\r\n")
	porcelain, err := runGitCmd(ctx, dir, "--no-optional-locks", "status", "--porcelain=v1", "-z", "-uall", "--", ".")
	if err != nil {
		return res
	}
	entries := strings.Split(porcelain, "\x00")
	for i := 0; i < len(entries); i++ {
		ln := entries[i]
		if len(ln) < 4 {
			continue
		}
		xy := ln[:2]
		// Porcelain -z gives repository-relative names, destination first.
		if strings.ContainsAny(xy, "RC") {
			i++
		}
		if !strings.HasPrefix(ln[3:], prefix) {
			continue
		}
		normPath := filepath.ToSlash(strings.TrimPrefix(ln[3:], prefix))
		st := "M"
		untracked := xy == "??"
		switch {
		case untracked:
			st = "?"
		case strings.Contains(xy, "A"):
			st = "A"
		case strings.Contains(xy, "D"):
			st = "D"
		case strings.Contains(xy, "R"):
			st = "R"
		}
		cnt := stats[normPath]
		res.Files = append(res.Files, GitFileChange{
			Path:      normPath,
			Status:    st,
			Added:     cnt[0],
			Deleted:   cnt[1],
			Untracked: untracked,
		})
	}
	return res
}

func (s *Server) resolveSessionGitDir(id string) (string, error) {
	sess, ok := s.loadAnySession(id)
	if !ok {
		return "", fmt.Errorf("session not found")
	}
	dir, err := s.projectDir(sess.Workdir, view)
	if err != nil {
		return "", err
	}
	fi, err := os.Stat(dir)
	if err != nil || !fi.IsDir() {
		return "", fmt.Errorf("workdir unavailable")
	}
	return dir, nil
}

func resolveSafeAbsChild(dir, rel string) (string, string, error) {
	clean, err := validateRelGitPath(rel)
	if err != nil {
		return "", "", err
	}
	absDir, err := filepath.Abs(dir)
	if err != nil {
		return "", "", err
	}
	target := filepath.Clean(filepath.Join(absDir, filepath.FromSlash(clean)))
	prefix := absDir + string(os.PathSeparator)
	if !strings.HasPrefix(target, prefix) {
		return "", "", fmt.Errorf("path escapes workdir")
	}
	return clean, target, nil
}

func collectGitFileDiff(ctx context.Context, dir, rel string, untracked bool) (string, bool, error) {
	clean, target, err := resolveSafeAbsChild(dir, rel)
	if err != nil {
		return "", false, err
	}
	const maxBytes = 200 * 1024
	if untracked {
		data, err := os.ReadFile(target)
		if err != nil {
			return "", false, err
		}
		truncated := false
		if len(data) > maxBytes {
			data = data[:maxBytes]
			truncated = true
		}
		if bytes.IndexByte(data, 0) >= 0 {
			return fmt.Sprintf("Binary file %s (%d bytes)", clean, len(data)), truncated, nil
		}
		lines := strings.Split(strings.ReplaceAll(string(data), "\r\n", "\n"), "\n")
		var b strings.Builder
		fmt.Fprintf(&b, "--- /dev/null\n+++ b/%s\n@@ -0,0 +1,%d @@\n", clean, len(lines))
		for _, ln := range lines {
			b.WriteByte('+')
			b.WriteString(ln)
			b.WriteByte('\n')
		}
		return b.String(), truncated, nil
	}
	diff, err := runGitCmd(ctx, dir, "--literal-pathspecs", "diff", "--relative", "HEAD", "--", clean)
	if err != nil || strings.TrimSpace(diff) == "" {
		u, _ := runGitCmd(ctx, dir, "--literal-pathspecs", "diff", "--relative", "--", clean)
		c, _ := runGitCmd(ctx, dir, "--literal-pathspecs", "diff", "--relative", "--cached", "--", clean)
		diff = strings.TrimSpace(u + "\n" + c)
	}
	truncated := false
	if len(diff) > maxBytes {
		diff = diff[:maxBytes] + "\n... (diff truncated)"
		truncated = true
	}
	return diff, truncated, nil
}

func discardGitFile(ctx context.Context, dir, rel string, untracked bool) error {
	clean, target, err := resolveSafeAbsChild(dir, rel)
	if err != nil {
		return err
	}
	if untracked {
		return os.Remove(target)
	}
	if _, err := runGitCmd(ctx, dir, "--literal-pathspecs", "checkout", "HEAD", "--", clean); err != nil {
		_, _ = runGitCmd(ctx, dir, "--literal-pathspecs", "reset", "HEAD", "--", clean)
		if _, err2 := runGitCmd(ctx, dir, "--literal-pathspecs", "checkout", "--", clean); err2 != nil {
			return err2
		}
	}
	return nil
}

type discardRequest struct {
	Path           string        `json:"path"`
	Untracked      bool          `json:"untracked"`
	ExpectedTarget *promptTarget `json:"expectedTarget"`
}

type commitRequest struct {
	Message        string        `json:"message"`
	Paths          []string      `json:"paths"`
	StageAll       bool          `json:"stageAll"`
	ExpectedTarget *promptTarget `json:"expectedTarget"`
}

func (s *Server) gitTargetCurrent(r *http.Request, local bool, id, dir string, target *promptTarget) bool {
	d, ok := s.loadAnySession(id)
	return ok && pathKey(canonicalDir(d.Workdir)) == pathKey(dir) && s.pinPrompt(httpActor(r, local), id, d, target, control)
}

// Reserve only after decoding the request. Revalidate the session and its
// control permission, and release before writing any response to the client.
func (s *Server) discardSessionGit(r *http.Request, local bool, id, dir string, body discardRequest) (int, error) {
	if !s.gitTargetCurrent(r, local, id, dir, body.ExpectedTarget) {
		return http.StatusConflict, fmt.Errorf("%s", changedTarget)
	}
	release, err := s.reserveWorkspaceChange(id, dir, false)
	if err != nil {
		return http.StatusConflict, err
	}
	defer release()
	if err := discardGitFile(r.Context(), dir, body.Path, body.Untracked); err != nil {
		return http.StatusBadRequest, err
	}
	return http.StatusOK, nil
}

func (s *Server) commitSessionGit(r *http.Request, local bool, id, dir string, body commitRequest) (string, int, error) {
	if !s.gitTargetCurrent(r, local, id, dir, body.ExpectedTarget) {
		return "", http.StatusConflict, fmt.Errorf("%s", changedTarget)
	}
	release, err := s.reserveWorkspaceChange(id, dir, false)
	if err != nil {
		return "", http.StatusConflict, err
	}
	defer release()
	hash, err := commitGitChanges(r.Context(), dir, body.Message, body.Paths, body.StageAll)
	if err != nil {
		return "", http.StatusBadRequest, err
	}
	return hash, http.StatusOK, nil
}

func (s *Server) handleSessionGitStatus(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	dir, err := s.resolveSessionGitDir(id)
	if err != nil {
		writeEncryptedJSON(w, r, http.StatusNotFound, map[string]string{"error": err.Error()})
		return
	}
	res := collectGitStatus(r.Context(), dir)
	writeEncryptedJSON(w, r, http.StatusOK, res)
}

func (s *Server) handleSessionGitDiff(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	dir, err := s.resolveSessionGitDir(id)
	if err != nil {
		writeEncryptedJSON(w, r, http.StatusNotFound, map[string]string{"error": err.Error()})
		return
	}
	var body struct {
		Path      string `json:"path"`
		Untracked bool   `json:"untracked"`
	}
	if err := readEncryptedJSON(r, &body); err != nil {
		writeEncryptedJSON(w, r, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}
	diff, truncated, err := collectGitFileDiff(r.Context(), dir, body.Path, body.Untracked)
	if err != nil {
		writeEncryptedJSON(w, r, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}
	writeEncryptedJSON(w, r, http.StatusOK, map[string]any{
		"path":      body.Path,
		"diff":      diff,
		"truncated": truncated,
	})
}

func (s *Server) handleSessionGitDiscard(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	dir, err := s.resolveSessionGitDir(id)
	if err != nil {
		writeEncryptedJSON(w, r, http.StatusNotFound, map[string]string{"error": err.Error()})
		return
	}
	var body discardRequest
	if err := readEncryptedJSON(r, &body); err != nil {
		writeEncryptedJSON(w, r, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}
	if code, err := s.discardSessionGit(r, false, id, dir, body); err != nil {
		writeEncryptedJSON(w, r, code, map[string]string{"error": err.Error()})
		return
	}
	res := collectGitStatus(r.Context(), dir)
	writeEncryptedJSON(w, r, http.StatusOK, res)
}

func commitGitChanges(ctx context.Context, dir, message string, paths []string, stageAll bool) (string, error) {
	msg := strings.TrimSpace(message)
	if msg == "" {
		return "", fmt.Errorf("提交说明不能为空")
	}
	if len([]rune(msg)) > 500 {
		return "", fmt.Errorf("提交说明不能超过 500 字")
	}
	if _, err := runGitCmd(ctx, dir, "rev-parse", "--is-inside-work-tree"); err != nil {
		return "", fmt.Errorf("当前目录不是 Git 仓库")
	}
	// A repository may contain several independent MeshDesk workspaces.
	// Both staging and committing must be scoped, including an existing index.
	selected, stage := []string{"."}, []string{"."}
	if len(paths) > 0 {
		selected, stage = nil, nil
		chosen := make(map[string]bool)
		for _, raw := range paths {
			clean, abs, err := resolveSafeAbsChild(dir, raw)
			if err != nil {
				return "", err
			}
			chosen[clean] = true
			selected = append(selected, clean)
			// commit --only takes deletions from HEAD, even when already
			// removed from the index and no longer known to git add.
			if _, err := os.Lstat(abs); !os.IsNotExist(err) {
				stage = append(stage, clean)
			}
		}
		// The UI shows the destination of a staged rename. Also include
		// its deleted source, never another project or a recreated file.
		status, err := runGitCmd(ctx, dir, "diff", "--cached", "--relative", "--name-status", "--find-renames", "-z", "--", ".")
		if err != nil {
			return "", err
		}
		fields := strings.Split(status, "\x00")
		for i := 0; i+1 < len(fields); i += 2 {
			if strings.HasPrefix(fields[i], "R") && i+2 < len(fields) {
				from, to := fields[i+1], fields[i+2]
				if chosen[to] && !chosen[from] && filepath.IsLocal(from) {
					if _, err := os.Lstat(filepath.Join(dir, from)); os.IsNotExist(err) {
						selected = append(selected, from)
					}
				}
				i++
			}
		}
	} else if !stageAll {
		return "", fmt.Errorf("请至少选择一个待提交文件")
	}
	if len(stage) > 0 {
		args := append([]string{"--literal-pathspecs", "add", "-A", "--"}, stage...)
		if _, err := runGitCmd(ctx, dir, args...); err != nil {
			return "", err
		}
	}
	args := append([]string{"--literal-pathspecs", "commit", "--only", "-m", msg, "--"}, selected...)
	if _, err := runGitCmd(ctx, dir, args...); err != nil {
		return "", err
	}
	hash, _ := runGitCmd(ctx, dir, "rev-parse", "--short", "HEAD")
	return strings.TrimSpace(hash), nil
}

func (s *Server) handleSessionGitCommit(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	dir, err := s.resolveSessionGitDir(id)
	if err != nil {
		writeEncryptedJSON(w, r, http.StatusNotFound, map[string]string{"error": err.Error()})
		return
	}
	var body commitRequest
	if err := readEncryptedJSON(r, &body); err != nil {
		writeEncryptedJSON(w, r, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}
	hash, code, err := s.commitSessionGit(r, false, id, dir, body)
	if err != nil {
		writeEncryptedJSON(w, r, code, map[string]string{"error": err.Error()})
		return
	}
	res := collectGitStatus(r.Context(), dir)
	writeEncryptedJSON(w, r, http.StatusOK, map[string]any{
		"ok":         true,
		"commitHash": hash,
		"status":     res,
	})
}
