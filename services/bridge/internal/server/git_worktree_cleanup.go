package server

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

// Verify both links. A directory under .meshdesk-worktrees can be a separate
// repository, or another checkout with its own branch and private index.
func worktreeAdmin(ctx context.Context, root, tree string) (string, string, error) {
	invalid := errors.New("工作树与当前仓库不匹配，请在本机核对")
	if pathKey(filepath.Dir(tree)) != pathKey(filepath.Join(root, ".meshdesk-worktrees")) {
		return "", "", invalid
	}
	resolve := func(dir, flag string) string {
		raw, err := runGitCmd(ctx, dir, "rev-parse", "--path-format=absolute", flag)
		if err != nil {
			return ""
		}
		return canonicalDir(strings.TrimRight(raw, "\r\n"))
	}
	common := resolve(root, "--git-common-dir")
	admin := resolve(tree, "--absolute-git-dir")
	if common == "" || admin == "" ||
		pathKey(resolve(root, "--show-toplevel")) != pathKey(root) ||
		pathKey(resolve(tree, "--show-toplevel")) != pathKey(tree) ||
		pathKey(filepath.Dir(admin)) != pathKey(filepath.Join(common, "worktrees")) ||
		pathKey(resolve(tree, "--git-common-dir")) != pathKey(common) {
		return "", "", invalid
	}
	link := filepath.Join(tree, ".git")
	info, err := os.Lstat(link)
	if err != nil || !info.Mode().IsRegular() {
		return "", "", invalid
	}
	raw, err := os.ReadFile(filepath.Join(admin, "gitdir"))
	if err != nil {
		return "", "", invalid
	}
	back := strings.TrimRight(string(raw), "\r\n")
	if !filepath.IsAbs(back) {
		back = filepath.Join(admin, back)
	}
	if pathKey(canonicalDir(back)) != pathKey(link) {
		return "", "", invalid
	}
	return common, admin, nil
}

func checkWorktreeClean(ctx context.Context, tree, admin string) error {
	entries, err := os.ReadDir(admin)
	if err != nil {
		return err
	}
	for _, entry := range entries {
		name := entry.Name()
		if strings.HasSuffix(name, ".lock") || strings.HasPrefix(name, "meshdesk-recovery-") {
			return errors.New("工作树的 Git 索引正在使用或仍有恢复副本，请先在本机核对")
		}
	}
	// Check the actual tree even after the private rename. Avoid cached
	// untracked/monitor results and do not let status refresh the index.
	git := func(args ...string) (string, error) {
		base := []string{"--no-optional-locks", "--git-dir=" + admin, "--work-tree=" + tree,
			"-c", "core.fsmonitor=false", "-c", "core.untrackedCache=false"}
		return runGitCmd(ctx, tree, append(base, args...)...)
	}
	// Lowercase flags include assume-unchanged. S is skip-worktree.
	// Refuse sparse/hidden entries and submodules rather than inferring
	// anything about their local contents from a clean porcelain status.
	files, err := git("ls-files", "--stage", "-v", "-z")
	if err != nil {
		return errors.New("无法核对 Git 索引，已停止清理")
	}
	for record := range strings.SplitSeq(files, "\x00") {
		if record != "" && (!strings.HasPrefix(record, "H ") || strings.HasPrefix(record, "H 160000 ")) {
			return errors.New("工作树含隐藏的索引项、冲突或子模块，请先在本机核对 git ls-files -v")
		}
	}
	status, err := git("status", "--porcelain=v1", "-z", "--untracked-files=normal",
		"--ignored=matching", "--ignore-submodules=none")
	if err != nil {
		return errors.New("无法核对工作树，已停止清理")
	}
	if status != "" {
		return errors.New("工作树含未提交、未跟踪或被忽略的文件，请先在本机核对并保存")
	}
	return nil
}

// Even a non-forced git worktree remove can permanently erase a late
// ignored file. Retire the checkout by same-volume renames only. Keeping
// the actual files (not a copy of HEAD) also preserves writes through open
// handles. Never prune other worktrees or recursively delete a user path.
func removeGitWorktree(ctx context.Context, root, tree string, current func() bool) (string, error) {
	common, admin, err := worktreeAdmin(ctx, root, tree)
	if err != nil {
		return "", err
	}
	before, err := os.Lstat(tree)
	if err != nil || !before.IsDir() {
		return "", errors.New("工作树已变化，请刷新后重新核对")
	}
	if err := checkWorktreeClean(ctx, tree, admin); err != nil {
		return "", err
	}
	pointer, err := os.ReadFile(filepath.Join(tree, ".git"))
	if err != nil {
		return "", err
	}
	// Prevent Git from pruning the registration while its old path is absent.
	lock := filepath.Join(admin, "locked")
	f, err := os.OpenFile(lock, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
	if err != nil {
		return "", errors.New("工作树已锁定或无法锁定，请在本机核对")
	}
	owner, err := f.Stat()
	_ = f.Close()
	ownsLock := func() bool {
		info, statErr := os.Lstat(lock)
		return statErr == nil && os.SameFile(owner, info)
	}
	defer func() {
		if ownsLock() {
			_ = os.Remove(lock)
		}
	}()
	if err != nil {
		return "", err
	}
	backup, err := os.MkdirTemp(common, "meshdesk-worktree-"+filepath.Base(admin)+"-")
	if err != nil {
		return "", err
	}
	// Remove only an empty reservation. A completed or interrupted backup stays.
	defer os.Remove(backup)
	if !current() {
		return "", errors.New(changedTarget)
	}
	now, err := os.Lstat(tree)
	if err != nil || !os.SameFile(before, now) || !ownsLock() || ctx.Err() != nil {
		return "", errors.New("工作树已变化，请刷新后重新核对")
	}
	files := filepath.Join(backup, "files")
	if err := os.Rename(tree, files); err != nil {
		return "", fmt.Errorf("无法原位保留工作树，已停止清理：%w", err)
	}
	partial := func() (string, error) {
		return backup, fmt.Errorf("工作树已保留但未能完成清理，请勿重试，请在本机核对 %s", backup)
	}
	restore := func(cause error) (string, error) {
		if _, err := os.Lstat(tree); !os.IsNotExist(err) || os.Rename(files, tree) != nil {
			return partial()
		}
		return "", cause
	}
	if err := checkWorktreeClean(ctx, files, admin); err != nil {
		return restore(err)
	}

	// A retired .git pointer must not attach to a later checkout that
	// reuses the same branch name. Save it separately alongside the index.
	link, saved := filepath.Join(files, ".git"), filepath.Join(backup, "git-link")
	got, err := os.ReadFile(link)
	if err != nil || !bytes.Equal(got, pointer) || !ownsLock() || ctx.Err() != nil {
		return restore(errors.New("工作树已变化，请刷新后重新核对"))
	}
	if err := os.Rename(link, saved); err != nil {
		return restore(err)
	}
	retired := filepath.Join(backup, "admin")
	if err := os.Rename(admin, retired); err != nil {
		if _, stat := os.Lstat(link); !os.IsNotExist(stat) || os.Rename(saved, link) != nil {
			return partial()
		}
		return restore(err)
	}
	lock = filepath.Join(retired, "locked")
	return backup, nil
}
