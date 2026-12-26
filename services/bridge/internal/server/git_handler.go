package server

import (
	"bytes"
	"context"
	"fmt"
	"io"
	"io/fs"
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
	OriginalPath string `json:"originalPath,omitempty"`
	Version      string `json:"version"`
	Path         string `json:"path"`
	Status       string `json:"status"` // M | A | D | R | ?
	Added        int    `json:"added"`
	Deleted      int    `json:"deleted"`
	Untracked    bool   `json:"untracked"`
}

type GitStatusResult struct {
	IsGitRepo bool            `json:"isGitRepo"`
	Branch    string          `json:"branch"`
	Workdir   string          `json:"workdir"`
	Files     []GitFileChange `json:"files"`
}

func runGitCmd(ctx context.Context, dir string, args ...string) (string, error) {
	return runGitInput(ctx, dir, nil, args...)
}

func runGitInput(ctx context.Context, dir string, input io.Reader, args ...string) (string, error) {
	cctx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	cmd := procutil.HideWindow(exec.CommandContext(cctx, "git", args...))
	cmd.Dir = dir
	cmd.Stdin = input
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
	clean := strings.ReplaceAll(rel, "\\", "/")
	if clean == "." || !fs.ValidPath(clean) || !filepath.IsLocal(clean) || strings.HasPrefix(clean, "-") || strings.ContainsRune(clean, '\x00') {
		return "", fmt.Errorf("invalid relative path")
	}
	return clean, nil
}

func exactGitPath(name string) bool {
	clean, err := validateRelGitPath(name)
	return err == nil && clean == name
}

func collectGitStatus(ctx context.Context, dir string) GitStatusResult {
	res := gitSnapshot(ctx, dir, nil)
	if len(res.Files) == 0 {
		return res
	}
	// Numstat -z keeps spaces, tabs and non-ASCII paths exactly as listed.
	stats := make(map[string][2]int)
	for _, args := range [][]string{
		{"diff", "--relative", "--no-renames", "--numstat", "-z", "--", "."},
		{"diff", "--cached", "--relative", "--no-renames", "--numstat", "-z", "--", "."},
	} {
		out, _ := runGitCmd(ctx, dir, args...)
		for _, ln := range strings.Split(out, "\x00") {
			fields := strings.SplitN(ln, "\t", 3)
			if len(fields) != 3 {
				continue
			}
			a, _ := strconv.Atoi(fields[0])
			d, _ := strconv.Atoi(fields[1])
			cur := stats[fields[2]]
			stats[fields[2]] = [2]int{cur[0] + a, cur[1] + d}
		}
	}
	for i, file := range res.Files {
		cnt := stats[file.Path]
		res.Files[i].Added, res.Files[i].Deleted = cnt[0], cnt[1]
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

func reviewedGitDiff(ctx context.Context, dir, path, version string, untracked bool) (string, bool, int, error) {
	if version == "" && untracked {
		// A legacy flag is not authority to read ignored files or Git metadata.
		listed := false
		for _, file := range gitSnapshot(ctx, dir, map[string]bool{}).Files {
			if file.Path == path && file.Untracked {
				listed = true
				break
			}
		}
		if !listed {
			return "", false, http.StatusConflict, errGitReview
		}
	}
	diff, truncated, err := collectGitFileDiff(ctx, dir, path, untracked)
	// Confirm the preview still describes the listed version before sending.
	if version != "" {
		if _, check := reviewedGitFile(ctx, dir, path, version, untracked); check != nil {
			return "", false, http.StatusConflict, check
		}
	}
	if err != nil {
		return "", false, http.StatusBadRequest, err
	}
	return diff, truncated, http.StatusOK, nil
}

func collectGitFileDiff(ctx context.Context, dir, clean string, untracked bool) (string, bool, error) {
	if !exactGitPath(clean) {
		return "", false, fmt.Errorf("invalid relative path")
	}
	const maxBytes = 200 * 1024
	if untracked {
		root, err := os.OpenRoot(dir)
		if err != nil {
			return "", false, err
		}
		defer root.Close()
		name := filepath.FromSlash(clean)
		fi, err := root.Lstat(name)
		if err != nil || !fi.Mode().IsRegular() {
			return "", false, fmt.Errorf("无法预览该文件")
		}
		f, err := root.Open(name)
		if err != nil {
			return "", false, err
		}
		defer f.Close()
		data, err := io.ReadAll(io.LimitReader(f, maxBytes+1))
		if err != nil {
			return "", false, err
		}
		truncated := false
		if len(data) > maxBytes {
			data = data[:maxBytes]
			truncated = true
		}
		if bytes.IndexByte(data, 0) >= 0 {
			return fmt.Sprintf("Binary file %s (%d bytes)", clean, fi.Size()), truncated, nil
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

func discardReviewedGitFile(ctx context.Context, dir string, file GitFileChange) error {
	if file.Status == "A" || file.Status == "R" {
		return fmt.Errorf("暂存的新增或重命名文件请在 Git 中处理，未更改文件或暂存区")
	}
	if file.Untracked {
		root, err := os.OpenRoot(dir)
		if err != nil {
			return err
		}
		defer root.Close()
		return root.Remove(filepath.FromSlash(file.Path))
	}
	// Never fall back to reset: a failed checkout of a staged addition
	// or rename would then silently unstage the user's changes.
	_, err := runGitCmd(ctx, dir, "--literal-pathspecs", "checkout", "HEAD", "--", file.Path)
	return err
}

type discardRequest struct {
	Version        string        `json:"version"`
	Path           string        `json:"path"`
	Untracked      bool          `json:"untracked"`
	ExpectedTarget *promptTarget `json:"expectedTarget"`
}

type commitRequest struct {
	Versions       map[string]string `json:"versions"`
	Message        string            `json:"message"`
	Paths          []string          `json:"paths"`
	StageAll       bool              `json:"stageAll"`
	ExpectedTarget *promptTarget     `json:"expectedTarget"`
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
	file, err := reviewedGitFile(r.Context(), dir, body.Path, body.Version, body.Untracked)
	if err != nil {
		return http.StatusConflict, err
	}
	// A project can lose control permission while hashing the working copy.
	if !s.gitTargetCurrent(r, local, id, dir, body.ExpectedTarget) {
		return http.StatusConflict, fmt.Errorf("%s", changedTarget)
	}
	if err := discardReviewedGitFile(r.Context(), dir, file); err != nil {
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
	files, err := gitSelection(r.Context(), dir, body.Paths, body.StageAll, body.Versions)
	if err != nil {
		return "", http.StatusConflict, err
	}
	if !s.gitTargetCurrent(r, local, id, dir, body.ExpectedTarget) {
		return "", http.StatusConflict, fmt.Errorf("%s", changedTarget)
	}
	hash, err := commitReviewedGitChanges(r.Context(), dir, body.Message, files)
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
		Version   string `json:"version"`
		Path      string `json:"path"`
		Untracked bool   `json:"untracked"`
	}
	if err := readEncryptedJSON(r, &body); err != nil {
		writeEncryptedJSON(w, r, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}
	diff, truncated, code, err := reviewedGitDiff(r.Context(), dir, body.Path, body.Version, body.Untracked)
	if err != nil {
		writeEncryptedJSON(w, r, code, map[string]string{"error": err.Error()})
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

func commitReviewedGitChanges(ctx context.Context, dir, message string, files []GitFileChange) (string, error) {
	msg := strings.TrimSpace(message)
	if msg == "" {
		return "", fmt.Errorf("提交说明不能为空")
	}
	if len([]rune(msg)) > 500 {
		return "", fmt.Errorf("提交说明不能超过 500 字")
	}
	if len(files) == 0 {
		return "", errGitReview
	}
	// Commit --only uses the working copy and HEAD, preserving unrelated
	// staged changes. Only previously untracked paths need git add.
	var selected, stage []string
	for _, file := range files {
		selected = append(selected, file.Path)
		if file.OriginalPath != "" {
			selected = append(selected, file.OriginalPath)
		}
		if file.Untracked {
			stage = append(stage, file.Path)
		}
	}
	// Pass exact NUL-delimited names on stdin, including for stage-all;
	// never broaden the selection to "." or hit Windows argv limits.
	apply := func(names []string, args ...string) error {
		input := strings.NewReader(strings.Join(names, "\x00") + "\x00")
		opts := append([]string{"--literal-pathspecs"}, args...)
		opts = append(opts, "--pathspec-from-file=-", "--pathspec-file-nul")
		_, err := runGitInput(ctx, dir, input, opts...)
		return err
	}
	if len(stage) > 0 {
		if err := apply(stage, "add"); err != nil {
			return "", err
		}
	}
	if err := apply(selected, "commit", "--only", "-m", msg); err != nil {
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
