package server

import (
	"context"
	"encoding/json"
	"fmt"
	"io/fs"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"strings"
)

type GitWorktreeInfo struct {
	Path   string `json:"path"`
	Branch string `json:"branch"`
	Head   string `json:"head"`
	IsMain bool   `json:"isMain"`
}

var safeBranchRe = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._/-]{0,63}$`)

func sanitizeWorktreeBranch(raw string) (string, error) {
	b := strings.TrimSpace(raw)
	b = strings.TrimPrefix(b, "refs/heads/")
	if !safeBranchRe.MatchString(b) || strings.Contains(b, "..") || strings.HasSuffix(b, "/") || strings.HasSuffix(b, ".lock") {
		return "", fmt.Errorf("分支名格式无效（仅支持字母、数字、. _ / -）")
	}
	return b, nil
}

func ensureWorktreeExcluded(ctx context.Context, repoDir string) {
	gitDirOut, err := runGitCmd(ctx, repoDir, "rev-parse", "--git-common-dir")
	if err != nil {
		return
	}
	gd := strings.TrimSpace(gitDirOut)
	if !filepath.IsAbs(gd) {
		gd = filepath.Join(repoDir, gd)
	}
	excPath := filepath.Join(gd, "info", "exclude")
	_ = os.MkdirAll(filepath.Dir(excPath), 0o755)
	prev, _ := os.ReadFile(excPath)
	if !strings.Contains(string(prev), ".meshdesk-worktrees/") {
		f, err := os.OpenFile(excPath, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o644)
		if err == nil {
			_, _ = f.WriteString("\n.meshdesk-worktrees/\n")
			_ = f.Close()
		}
	}
}

func listGitWorktrees(ctx context.Context, repoDir string) ([]GitWorktreeInfo, error) {
	out, err := runGitCmd(ctx, repoDir, "worktree", "list", "--porcelain")
	if err != nil {
		return nil, err
	}
	var list []GitWorktreeInfo
	var cur *GitWorktreeInfo
	for _, line := range strings.Split(out, "\n") {
		s := strings.TrimSpace(line)
		if s == "" {
			if cur != nil && cur.Path != "" {
				list = append(list, *cur)
			}
			cur = nil
			continue
		}
		if strings.HasPrefix(s, "worktree ") {
			cur = &GitWorktreeInfo{Path: strings.TrimSpace(strings.TrimPrefix(s, "worktree ")), IsMain: len(list) == 0}
		} else if cur != nil && strings.HasPrefix(s, "HEAD ") {
			h := strings.TrimSpace(strings.TrimPrefix(s, "HEAD "))
			if len(h) > 8 {
				h = h[:8]
			}
			cur.Head = h
		} else if cur != nil && strings.HasPrefix(s, "branch ") {
			cur.Branch = strings.TrimPrefix(strings.TrimSpace(strings.TrimPrefix(s, "branch ")), "refs/heads/")
		}
	}
	if cur != nil && cur.Path != "" {
		list = append(list, *cur)
	}
	return list, nil
}

func (s *Server) reserveWorktree(ctx context.Context, repoDir string) (string, func(), error) {
	top, err := runGitCmd(ctx, repoDir, "rev-parse", "--show-toplevel")
	if err != nil {
		return "", nil, fmt.Errorf("当前目录不是 Git 仓库")
	}
	root, err := s.explicitDir(strings.TrimSpace(top), control)
	if err != nil {
		return "", nil, err
	}
	release, err := s.reserveWorkspaceChange("", root, false)
	return root, release, err
}

func (s *Server) createWorkspaceTree(ctx context.Context, dir, branch string) (GitWorktreeInfo, error) {
	root, release, err := s.reserveWorktree(ctx, dir)
	if err != nil {
		return GitWorktreeInfo{}, err
	}
	defer release()
	return createGitWorktree(ctx, root, branch)
}

func createGitWorktree(ctx context.Context, repoDir, branchRaw string) (GitWorktreeInfo, error) {
	topOut, err := runGitCmd(ctx, repoDir, "rev-parse", "--show-toplevel")
	if err != nil {
		return GitWorktreeInfo{}, fmt.Errorf("当前目录不是 Git 仓库")
	}
	repoRoot := strings.TrimSpace(topOut)
	branch, err := sanitizeWorktreeBranch(branchRaw)
	if err != nil {
		return GitWorktreeInfo{}, err
	}
	ensureWorktreeExcluded(ctx, repoRoot)
	safeDirName := strings.NewReplacer("/", "-", "\\", "-", " ", "-").Replace(branch)
	wtRoot := filepath.Join(repoRoot, ".meshdesk-worktrees")
	if err := os.MkdirAll(wtRoot, 0o755); err != nil {
		return GitWorktreeInfo{}, err
	}
	wtPath := filepath.Join(wtRoot, safeDirName)
	if _, err := os.Stat(wtPath); err == nil {
		return GitWorktreeInfo{}, fmt.Errorf("Worktree 目录已存在: %s", safeDirName)
	}
	// If branch already exists, attach it; otherwise create a new branch from HEAD.
	if _, err := runGitCmd(ctx, repoRoot, "show-ref", "--verify", "--quiet", "refs/heads/"+branch); err == nil {
		_, err = runGitCmd(ctx, repoRoot, "worktree", "add", wtPath, branch)
	} else {
		_, err = runGitCmd(ctx, repoRoot, "worktree", "add", "-b", branch, wtPath)
	}
	if err != nil {
		return GitWorktreeInfo{}, err
	}
	head, _ := runGitCmd(ctx, wtPath, "rev-parse", "--short", "HEAD")
	return GitWorktreeInfo{Path: wtPath, Branch: branch, Head: strings.TrimSpace(head)}, nil
}

func removeGitWorktree(ctx context.Context, repoDir, wtPath string, force bool) error {
	clean := filepath.Clean(strings.TrimSpace(wtPath))
	if !strings.Contains(filepath.ToSlash(clean), "/.meshdesk-worktrees/") {
		return fmt.Errorf("出于安全保护，仅允许移除 .meshdesk-worktrees 下的隔离工作区")
	}
	args := []string{"worktree", "remove"}
	if force {
		args = append(args, "--force")
	}
	args = append(args, clean)
	_, err := runGitCmd(ctx, repoDir, args...)
	if err == nil {
		_, _ = runGitCmd(ctx, repoDir, "worktree", "prune")
	}
	return err
}

func listWorkspaceFiles(dir, query string, limit int) []string {
	if limit <= 0 || limit > 80 {
		limit = 30
	}
	q := strings.ToLower(strings.TrimSpace(query))
	skipDirs := map[string]bool{".git": true, "node_modules": true, ".meshdesk-worktrees": true, "dist": true, "build": true, ".next": true, "vendor": true, "__pycache__": true}
	out := make([]string, 0, limit)
	_ = filepath.WalkDir(dir, func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return nil
		}
		if d.IsDir() {
			if path != dir && skipDirs[d.Name()] {
				return filepath.SkipDir
			}
			return nil
		}
		rel, rerr := filepath.Rel(dir, path)
		if rerr != nil {
			return nil
		}
		rel = filepath.ToSlash(rel)
		if q == "" || strings.Contains(strings.ToLower(rel), q) {
			out = append(out, rel)
			if len(out) >= limit {
				return fs.SkipAll
			}
		}
		return nil
	})
	return out
}

func (s *Server) handleLocalWorktrees(w http.ResponseWriter, r *http.Request) {
	switch r.Method {
	case http.MethodGet:
		dir, err := s.newProjectDir(strings.TrimSpace(r.URL.Query().Get("workdir")), control)
		if err != nil {
			writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": "workdir 不在白名单内"})
			return
		}
		list, err := listGitWorktrees(r.Context(), dir)
		if err != nil {
			writePlainJSON(w, http.StatusOK, map[string]any{"isGitRepo": false, "worktrees": []GitWorktreeInfo{}})
			return
		}
		writePlainJSON(w, http.StatusOK, map[string]any{"isGitRepo": true, "worktrees": list})
	case http.MethodPost:
		var body struct {
			Workdir string `json:"workdir"`
			Branch  string `json:"branch"`
		}
		if json.NewDecoder(r.Body).Decode(&body) != nil {
			writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": "参数无效"})
			return
		}
		safeDir, err := s.newProjectDir(body.Workdir, control)
		if err != nil {
			writePlainJSON(w, http.StatusForbidden, map[string]string{"error": err.Error()})
			return
		}
		wt, err := s.createWorkspaceTree(r.Context(), safeDir, body.Branch)
		if err != nil {
			writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		writePlainJSON(w, http.StatusOK, map[string]any{"ok": true, "worktree": wt})
	case http.MethodDelete:
		var body struct {
			Workdir      string `json:"workdir"`
			WorktreePath string `json:"worktreePath"`
			Force        bool   `json:"force"`
		}
		if json.NewDecoder(r.Body).Decode(&body) != nil {
			writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": "参数无效"})
			return
		}
		safeDir, err := s.newProjectDir(body.Workdir, control)
		if err != nil {
			writePlainJSON(w, http.StatusForbidden, map[string]string{"error": err.Error()})
			return
		}
		root, release, err := s.reserveWorktree(r.Context(), safeDir)
		if err != nil {
			writePlainJSON(w, http.StatusConflict, map[string]string{"error": err.Error()})
			return
		}
		defer release()
		target, err := s.explicitDir(body.WorktreePath, control)
		if err != nil || pathKey(filepath.Dir(target)) != pathKey(filepath.Join(root, ".meshdesk-worktrees")) {
			writePlainJSON(w, http.StatusForbidden, map[string]string{"error": "工作区不属于当前项目"})
			return
		}
		if err := removeGitWorktree(r.Context(), root, target, body.Force); err != nil {
			writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		writePlainJSON(w, http.StatusOK, map[string]any{"ok": true})
	default:
		http.NotFound(w, r)
	}
}
