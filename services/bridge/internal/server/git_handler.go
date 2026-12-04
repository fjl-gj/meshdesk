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
		{"diff", "--numstat"},
		{"diff", "--cached", "--numstat"},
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

	porcelain, err := runGitCmd(ctx, dir, "status", "--porcelain=v1", "-uall")
	if err != nil {
		return res
	}
	for _, ln := range strings.Split(porcelain, "\n") {
		if len(ln) < 4 {
			continue
		}
		xy := ln[:2]
		rawPath := strings.TrimSpace(ln[3:])
		if idx := strings.Index(rawPath, " -> "); idx >= 0 {
			rawPath = strings.TrimSpace(rawPath[idx+4:])
		}
		rawPath = strings.Trim(rawPath, `"`)
		normPath := filepath.ToSlash(rawPath)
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
	dir := strings.TrimSpace(sess.Workdir)
	if dir == "" {
		if dirs := s.getAllowedDirs(); len(dirs) > 0 {
			dir = dirs[0]
		}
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
	diff, err := runGitCmd(ctx, dir, "diff", "HEAD", "--", clean)
	if err != nil || strings.TrimSpace(diff) == "" {
		u, _ := runGitCmd(ctx, dir, "diff", "--", clean)
		c, _ := runGitCmd(ctx, dir, "diff", "--cached", "--", clean)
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
	if _, err := runGitCmd(ctx, dir, "checkout", "HEAD", "--", clean); err != nil {
		_, _ = runGitCmd(ctx, dir, "reset", "HEAD", "--", clean)
		if _, err2 := runGitCmd(ctx, dir, "checkout", "--", clean); err2 != nil {
			return err2
		}
	}
	return nil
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
	var body struct {
		Path      string `json:"path"`
		Untracked bool   `json:"untracked"`
	}
	if err := readEncryptedJSON(r, &body); err != nil {
		writeEncryptedJSON(w, r, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}
	if err := discardGitFile(r.Context(), dir, body.Path, body.Untracked); err != nil {
		writeEncryptedJSON(w, r, http.StatusBadRequest, map[string]string{"error": err.Error()})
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
	if len(paths) > 0 {
		cleanPaths := make([]string, 0, len(paths))
		for _, raw := range paths {
			clean, _, err := resolveSafeAbsChild(dir, raw)
			if err != nil {
				return "", err
			}
			cleanPaths = append(cleanPaths, clean)
		}
		args := append([]string{"add", "-A", "--"}, cleanPaths...)
		if _, err := runGitCmd(ctx, dir, args...); err != nil {
			return "", err
		}
	} else if stageAll {
		if _, err := runGitCmd(ctx, dir, "add", "-A"); err != nil {
			return "", err
		}
	} else {
		return "", fmt.Errorf("请至少选择一个待提交文件")
	}
	if _, err := runGitCmd(ctx, dir, "commit", "-m", msg); err != nil {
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
	var body struct {
		Message  string   `json:"message"`
		Paths    []string `json:"paths"`
		StageAll bool     `json:"stageAll"`
	}
	if err := readEncryptedJSON(r, &body); err != nil {
		writeEncryptedJSON(w, r, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}
	hash, err := commitGitChanges(r.Context(), dir, body.Message, body.Paths, body.StageAll)
	if err != nil {
		writeEncryptedJSON(w, r, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}
	res := collectGitStatus(r.Context(), dir)
	writeEncryptedJSON(w, r, http.StatusOK, map[string]any{
		"ok":         true,
		"commitHash": hash,
		"status":     res,
	})
}
