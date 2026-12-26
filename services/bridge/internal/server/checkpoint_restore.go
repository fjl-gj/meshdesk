package server

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"unicode/utf8"
)

var checkpointRef = regexp.MustCompile(`^refs/meshdesk/checkpoints/[a-zA-Z0-9._-]+/[0-9]+$`)

type restoreRequest struct {
	Ref     string   `json:"ref"`
	Version string   `json:"version"`
	Mode    string   `json:"mode"`
	Paths   []string `json:"paths"`
}
type restorePreview struct {
	Version                  string   `json:"version"`
	Changed                  []string `json:"changed"`
	Added                    []string `json:"added"`
	Staged                   []string `json:"staged"`
	workspace, index, target string
}

// Restore and admission share the same short critical section. Never hold
// the server mutex while Git runs, or block turns in unrelated directories.
func overlapsWorkspace(a, b string) bool {
	if a == "" || b == "" {
		return false
	}
	a, b = pathKey(a), pathKey(b)
	if len(a) > len(b) {
		a, b = b, a
	}
	rel, err := filepath.Rel(a, b)
	return err == nil && filepath.IsLocal(rel)
}

func (s *Server) restoringLocked(dir string) bool {
	for _, other := range s.restoring {
		if overlapsWorkspace(dir, other) {
			return true
		}
	}
	return false
}

func (s *Server) reserveRestore(id, dir string) (func(), error) {
	s.sessionGate.Lock()
	defer s.sessionGate.Unlock()
	current, err := s.resolveSessionGitDir(id)
	if err != nil || pathKey(current) != pathKey(dir) {
		return nil, fmt.Errorf("会话或工作目录已变化，请重新打开")
	}
	if _, err = s.projectDir(current, control); err != nil {
		return nil, err
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.restoring[id] != "" || s.restoringLocked(dir) {
		return nil, fmt.Errorf("该工作区正在恢复快照")
	}
	// A native writer may outlive its HTTP request or detached run.
	for writer := range s.writers {
		if overlapsWorkspace(writer.dir, dir) {
			return nil, fmt.Errorf("请等待工作区写入结束后再恢复快照")
		}
	}
	for r := range s.gwTurns {
		if overlapsWorkspace(r.dir, dir) {
			return nil, fmt.Errorf("该工作区有网关任务运行，请等待结束")
		}
	}
	for _, r := range s.runs {
		if r.id == id || overlapsWorkspace(r.dir, dir) {
			return nil, fmt.Errorf("该工作区有任务运行，请等待结束")
		}
	}
	for sid, queue := range s.queues {
		for _, q := range queue {
			if sid == id || overlapsWorkspace(q.dir, dir) {
				return nil, fmt.Errorf("该工作区有排队任务，请先处理")
			}
		}
	}
	if s.restoring == nil {
		s.restoring = make(map[string]string)
	}
	s.restoring[id] = dir
	return func() { s.mu.Lock(); delete(s.restoring, id); s.mu.Unlock() }, nil
}

// Build the snapshot from a private index. Scope git add to the session,
// not to siblings of a nested workspace. Unmerged indexes fail closed.
func checkpointTrees(ctx context.Context, dir string) (string, string, error) {
	idx, err := runGitCmd(ctx, dir, "write-tree")
	if err != nil {
		return "", "", err
	}
	idx = strings.TrimSpace(idx)
	tmp, err := os.MkdirTemp("", "meshdesk-tree-")
	if err != nil {
		return "", "", err
	}
	defer os.RemoveAll(tmp)
	env := []string{"GIT_INDEX_FILE=" + filepath.Join(tmp, "index")}
	if _, err = runGitEnvCmd(ctx, dir, env, "read-tree", idx); err != nil {
		return "", "", err
	}
	if _, err = runGitEnvCmd(ctx, dir, env, "add", "-A", "--", "."); err != nil {
		return "", "", err
	}
	raw, err := runGitEnvCmd(ctx, dir, env, "write-tree")
	return strings.TrimSpace(raw), idx, err
}

func previewCheckpoint(ctx context.Context, dir, ref string) (restorePreview, error) {
	var p restorePreview
	if !checkpointRef.MatchString(ref) {
		return p, fmt.Errorf("无效快照")
	}
	target, err := runGitCmd(ctx, dir, "rev-parse", "--verify", ref+"^{tree}")
	if err != nil {
		return p, err
	}
	p.target = strings.TrimSpace(target)
	p.workspace, p.index, err = checkpointTrees(ctx, dir)
	if err != nil {
		return p, err
	}
	p.Version = p.target + ":" + p.workspace + ":" + p.index
	diff, err := runGitEnvCmd(ctx, dir, nil, "diff", "--no-ext-diff", "--relative", "--name-status", "--no-renames", "-z", p.target, p.workspace, "--", ".")
	if err != nil {
		return p, err
	}
	entries := strings.Split(strings.TrimSuffix(diff, "\x00"), "\x00")
	for i := 0; i+1 < len(entries); i += 2 {
		path := entries[i+1]
		if !utf8.ValidString(path) || !filepath.IsLocal(path) {
			return p, fmt.Errorf("快照含不支持的文件名")
		}
		switch entries[i] {
		case "A":
			p.Added = append(p.Added, path)
		case "D":
			// A file ignored by today's rules is absent from the backup. Never overwrite it.
			if _, err := os.Lstat(filepath.Join(dir, path)); !os.IsNotExist(err) {
				return p, fmt.Errorf("路径被占用，无法安全恢复 %s", path)
			}
			p.Changed = append(p.Changed, path)
		case "M":
			p.Changed = append(p.Changed, path)
		default:
			return p, fmt.Errorf("文件类型发生变化，请手动检查 %s", path)
		}
	}
	staged, err := runGitEnvCmd(ctx, dir, nil, "diff", "--cached", "--relative", "--no-renames", "--name-only", "-z", "--", ".")
	if err != nil {
		return p, err
	}
	if staged != "" {
		p.Staged = strings.Split(strings.TrimSuffix(staged, "\x00"), "\x00")
	}
	return p, nil
}

func applyCheckpoint(ctx context.Context, dir, id string, req restoreRequest) (string, error) {
	if !strings.HasPrefix(req.Ref, "refs/meshdesk/checkpoints/"+safeCheckpointSessionKey(id)+"/") {
		return "", fmt.Errorf("快照不属于当前会话")
	}
	p, err := previewCheckpoint(ctx, dir, req.Ref)
	if err != nil {
		return "", err
	}
	if req.Version != p.Version {
		return "", fmt.Errorf("工作区、暂存区或快照已变化，请重新预览")
	}
	paths := p.Changed
	switch req.Mode {
	case "selected":
		valid := map[string]bool{}
		for _, path := range p.Changed {
			valid[path] = true
		}
		for _, path := range req.Paths {
			if !valid[path] {
				return "", fmt.Errorf("文件不在本次预览内")
			}
			delete(valid, path)
		}
		paths = req.Paths
	case "overlay":
	case "full":
		paths = append(paths, p.Added...)
	default:
		return "", fmt.Errorf("请明确选择恢复范围")
	}
	if len(paths) == 0 {
		return "", fmt.Errorf("未选择要恢复的文件")
	}
	cp, err := saveCheckpointTree(ctx, dir, id, "恢复前工作区备份", p.workspace)
	if err != nil {
		return "", err
	}
	indexRef := strings.Replace(cp.Ref, "/checkpoints/", "/index-backups/", 1)
	if _, err = runGitCmd(ctx, dir, "update-ref", indexRef, p.index, ""); err != nil {
		return cp.Ref, err
	}
	tmp, err := os.MkdirTemp("", "meshdesk-restore-")
	if err != nil {
		return cp.Ref, err
	}
	defer os.RemoveAll(tmp)
	// The private index also represents untracked additions. Only the explicit
	// full mode includes those paths in the restore operation.
	env := []string{"GIT_INDEX_FILE=" + filepath.Join(tmp, "index"), "GIT_LITERAL_PATHSPECS=1"}
	if _, err = runGitEnvCmd(ctx, dir, env, "read-tree", p.workspace); err != nil {
		return cp.Ref, err
	}
	file := filepath.Join(tmp, "paths")
	if err = os.WriteFile(file, []byte(strings.Join(paths, "\x00")+"\x00"), 0600); err != nil {
		return cp.Ref, err
	}
	current, idx, err := checkpointTrees(ctx, dir)
	if err != nil || current != p.workspace || idx != p.index {
		return cp.Ref, fmt.Errorf("备份期间文件或暂存区有变化，请重新预览")
	}
	if _, err = runGitEnvCmd(ctx, dir, env, "restore", "--worktree", "--source="+p.target, "--pathspec-from-file="+file, "--pathspec-file-nul"); err != nil {
		return cp.Ref, err
	}
	after, err := previewCheckpoint(ctx, dir, req.Ref)
	if err != nil {
		return cp.Ref, err
	}
	if after.index != p.index || after.target != p.target {
		return cp.Ref, fmt.Errorf("暂存区或快照发生变化，请核对工作区")
	}
	selected := map[string]bool{}
	for _, path := range paths {
		selected[path] = true
	}
	for _, path := range append(after.Changed, after.Added...) {
		if selected[path] || req.Mode == "full" {
			return cp.Ref, fmt.Errorf("恢复未完成，请核对 %s", path)
		}
	}
	return cp.Ref, nil
}
