package server

import (
	"bytes"
	"context"
	"crypto/sha256"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

var errWorktreeReview = errors.New("工作树实例、分支或提交已变化，请刷新后重新核对")
var errWorktreeBisect = errors.New("此工作树正在进行 Git 二分查找，请先在本机结束二分查找后再清理")
var errWorktreeNotes = errors.New("此工作树仍有 Git 备注合并状态，请先在本机核对并完成或中止备注合并")

// Bisect and notes merges can leave a clean index and an unchanged HEAD.
// They belong to this checkout and prevent retirement, not ordinary commits.
func checkWorktreeOperation(admin string) error {
	if err := checkGitOperation(admin); err != nil {
		return err
	}
	if _, err := os.Lstat(filepath.Join(admin, "BISECT_START")); !os.IsNotExist(err) {
		return errWorktreeBisect
	}
	for _, marker := range []string{"NOTES_MERGE_PARTIAL", "NOTES_MERGE_REF"} {
		if _, err := os.Lstat(filepath.Join(admin, marker)); !os.IsNotExist(err) {
			return errWorktreeNotes
		}
	}
	// A completed merge may leave an empty directory. Preserve unresolved
	// edits even if the refs disappeared, and never follow a replacement link.
	notes := filepath.Join(admin, "NOTES_MERGE_WORKTREE")
	info, err := os.Lstat(notes)
	if os.IsNotExist(err) {
		return nil
	}
	if err != nil || !info.IsDir() {
		return errWorktreeNotes
	}
	if files, err := os.ReadDir(notes); err != nil || len(files) != 0 {
		return errWorktreeNotes
	}
	return nil
}

// The checkout and its private registration can be recreated under identical
// names, even on the same branch and commit. Bind both links and their parent
// directories without writing a marker into an existing checkout on GET.
func worktreeInstance(root, tree, admin string) string {
	h := sha256.New()
	fmt.Fprintf(h, "%s\x00%s\x00", pathKey(root), pathKey(admin))
	for _, entry := range []struct {
		path string
		dir  bool
	}{
		{root, true}, {tree, true}, {filepath.Dir(filepath.Dir(admin)), true}, {admin, true},
		{filepath.Join(tree, ".git"), false}, {filepath.Join(admin, "gitdir"), false},
		{filepath.Join(admin, "HEAD"), false},
	} {
		id := worktreeFileID(entry.path, entry.dir)
		if id == "" {
			return ""
		}
		fmt.Fprintf(h, "%s\x00", id)
	}
	return fmt.Sprintf("%x", h.Sum(nil))
}

// This is a precondition for one session, not an access grant.
func worktreeReview(id, tree, instance, branch, head string) string {
	if instance == "" || branch == "" || head == "" || head == "(initial)" {
		return ""
	}
	return fmt.Sprintf("%x", sha256.Sum256([]byte(strings.Join([]string{id, pathKey(tree), instance, branch, head}, "\x00"))))
}

func (s *Server) localGitStatus(ctx context.Context, id, tree string) GitStatusResult {
	parent := filepath.Dir(tree)
	if filepath.Base(parent) != ".meshdesk-worktrees" {
		return collectGitStatus(ctx, tree)
	}
	root, rootErr := s.explicitDir(filepath.Dir(parent), control)
	_, treeErr := s.explicitDir(tree, control)
	if rootErr != nil || treeErr != nil {
		return collectGitStatus(ctx, tree)
	}
	_, admin, err := worktreeAdmin(ctx, root, tree)
	if err != nil {
		return collectGitStatus(ctx, tree)
	}
	before := worktreeInstance(root, tree, admin)
	res := collectGitStatus(ctx, tree)
	if err := checkWorktreeOperation(admin); err != nil {
		res.WorktreeBlockReason = err.Error()
	} else if before != "" && len(res.Files) == 0 && before == worktreeInstance(root, tree, admin) {
		res.WorktreeReview = worktreeReview(id, tree, before, res.Branch, res.head)
	}
	return res
}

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

func checkWorktreeClean(ctx context.Context, tree, admin string, reviewed func(branch, head string) bool, indexLock *worktreeLock) error {
	if err := checkWorktreeOperation(admin); err != nil {
		return err
	}
	entries, err := os.ReadDir(admin)
	if err != nil {
		return err
	}
	for _, entry := range entries {
		name := entry.Name()
		if indexLock != nil && name == "index.lock" && indexLock.held() {
			continue
		}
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
	status, err := git("status", "--porcelain=v2", "--branch", "--no-ahead-behind", "-z", "--untracked-files=normal",
		"--ignored=matching", "--ignore-submodules=none")
	if err != nil {
		return errors.New("无法核对工作树，已停止清理")
	}
	var branch, head string
	for row := range strings.SplitSeq(status, "\x00") {
		if v, ok := strings.CutPrefix(row, "# branch.oid "); ok {
			head = v
		} else if v, ok := strings.CutPrefix(row, "# branch.head "); ok {
			branch = v
		} else if row != "" && !strings.HasPrefix(row, "# ") {
			return errors.New("工作树含未提交、未跟踪或被忽略的文件，请先在本机核对并保存")
		}
	}
	if !reviewed(branch, head) {
		return errWorktreeReview
	}
	return nil
}

// Both Git locks move with the private registration. Release only our own
// lock files, even if another process recreates a checkout under this name.
type worktreeLock struct {
	path  string
	owner os.FileInfo
}

func takeWorktreeLock(admin, name string) (*worktreeLock, error) {
	path := filepath.Join(admin, name)
	f, err := os.OpenFile(path, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
	if err != nil {
		return nil, err
	}
	owner, err := f.Stat()
	_ = f.Close()
	if err != nil {
		return nil, err
	}
	return &worktreeLock{path, owner}, nil
}

func (l *worktreeLock) held() bool {
	info, err := os.Lstat(l.path)
	return err == nil && os.SameFile(l.owner, info)
}

func (l *worktreeLock) release() {
	if l.held() {
		_ = os.Remove(l.path)
	}
}

// Even a non-forced git worktree remove can permanently erase a late
// ignored file. Retire the checkout by same-volume renames only. Keeping
// the actual files (not a copy of HEAD) also preserves writes through open
// handles. Never prune other worktrees or recursively delete a user path.
func removeGitWorktree(ctx context.Context, root, tree, sessionID, review string, current func() bool) (string, error) {
	common, admin, err := worktreeAdmin(ctx, root, tree)
	if err != nil {
		return "", err
	}
	before, err := os.Lstat(tree)
	if err != nil || !before.IsDir() {
		return "", errors.New("工作树已变化，请刷新后重新核对")
	}
	instance := worktreeInstance(root, tree, admin)
	reviewed := func(branch, head string) bool {
		return review != "" && review == worktreeReview(sessionID, tree, instance, branch, head)
	}
	if err := checkWorktreeClean(ctx, tree, admin, reviewed, nil); err != nil {
		return "", err
	}
	pointer, err := os.ReadFile(filepath.Join(tree, ".git"))
	if err != nil {
		return "", err
	}
	// Prevent Git from pruning the registration while its old path is absent.
	lock, err := takeWorktreeLock(admin, "locked")
	if err != nil {
		return "", errors.New("工作树已锁定或无法锁定，请在本机核对")
	}
	defer lock.release()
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
	if err != nil || !os.SameFile(before, now) || !lock.held() || ctx.Err() != nil || worktreeInstance(root, tree, admin) != instance {
		return "", errWorktreeReview
	}
	// "locked" prevents pruning, not ordinary Git writers. Exclude index
	// writers across both renames and recheck operations after taking it.
	indexLock, err := takeWorktreeLock(admin, "index.lock")
	if err != nil {
		return "", errors.New("工作树的 Git 索引正在使用或无法锁定，请先在本机核对")
	}
	defer indexLock.release()
	if err := checkWorktreeOperation(admin); err != nil {
		return "", err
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
	if err := checkWorktreeClean(ctx, files, admin, reviewed, indexLock); err != nil {
		return restore(err)
	}

	// A retired .git pointer must not attach to a later checkout that
	// reuses the same branch name. Save it separately alongside the index.
	link, saved := filepath.Join(files, ".git"), filepath.Join(backup, "git-link")
	got, err := os.ReadFile(link)
	if err != nil || !bytes.Equal(got, pointer) || !lock.held() || !indexLock.held() || ctx.Err() != nil || worktreeInstance(root, files, admin) != instance {
		return restore(errWorktreeReview)
	}
	if err := checkWorktreeOperation(admin); err != nil {
		return restore(err)
	}
	if err := os.Rename(link, saved); err != nil {
		return restore(err)
	}
	restoreLink := func(cause error) (string, error) {
		if _, stat := os.Lstat(link); !os.IsNotExist(stat) || os.Rename(saved, link) != nil {
			return partial()
		}
		return restore(cause)
	}
	retired := filepath.Join(backup, "admin")
	if err := os.Rename(admin, retired); err != nil {
		return restoreLink(err)
	}
	lock.path = filepath.Join(retired, "locked")
	indexLock.path = filepath.Join(retired, "index.lock")
	// Neither Git lock serializes notes or bisect metadata. Inspect the
	// registration we actually moved, not a new checkout at the old path.
	if err := checkWorktreeOperation(retired); err != nil {
		if _, stat := os.Lstat(admin); !os.IsNotExist(stat) || !lock.held() || !indexLock.held() || os.Rename(retired, admin) != nil {
			return partial()
		}
		lock.path = filepath.Join(admin, "locked")
		indexLock.path = filepath.Join(admin, "index.lock")
		return restoreLink(err)
	}
	return backup, nil
}
