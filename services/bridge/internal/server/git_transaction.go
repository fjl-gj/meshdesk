package server

import (
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"time"
)

var errGitOverlap = fmt.Errorf("文件和目录路径冲突，请在 Git 中处理，或确认完整的替换范围。%w", errGitReview)
var errGitIndexBusy = errors.New("暂存区正在使用或无法替换，本次未提交或撤销。请关闭占用程序，刷新后重新核对")
var errGitInProgress = errors.New("请先在 Git 中完成或中止当前合并、变基、拣选或还原操作")

// A resolved conflict can leave no diff while Git still expects --continue.
// These markers belong to the individual checkout, not the shared Git dir.
func checkGitOperation(admin string) error {
	for _, marker := range []string{"MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "rebase-apply", "rebase-merge", "sequencer"} {
		if _, err := os.Lstat(filepath.Join(admin, marker)); !os.IsNotExist(err) {
			return errGitInProgress
		}
	}
	return nil
}

type gitIndexTxn struct {
	index, lock string
	release     func()
	commitHash  string
}

func (tx *gitIndexTxn) reserve() error {
	release, err := reserveIndexReplacement(tx.index)
	tx.release = release
	return err
}

func (tx *gitIndexTxn) unreserve() {
	if tx.release != nil {
		tx.release()
		tx.release = nil
	}
}

type gitPartialWrite struct {
	commitHash, recovery string
}

func (e *gitPartialWrite) Error() string {
	action := "工作区已撤销"
	if e.commitHash != "" {
		action = "已创建提交 " + e.commitHash
	}
	return action + "，暂存区未能同步。请勿重复操作，请在本机 Git 中核对状态。待恢复索引位于 Git 目录下的 " + e.recovery
}

// After an irreversible action only retry the atomic rename. Never repeat
// the action or reset the user's working files. Keep the intended index
// for manual comparison, never restore it over a newer index automatically.
func (tx *gitIndexTxn) publish() error {
	tx.unreserve()
	for attempt := 0; ; attempt++ {
		if err := os.Rename(tx.lock, tx.index); err == nil {
			tx.lock = ""
			return nil
		}
		if attempt == 4 {
			break
		}
		time.Sleep((15 * time.Millisecond) << attempt)
	}
	recovery := filepath.Base(tx.lock)
	if dir, err := os.MkdirTemp(filepath.Dir(tx.index), "meshdesk-recovery-"); err == nil {
		if os.Rename(tx.lock, filepath.Join(dir, "index")) == nil {
			recovery = filepath.Base(dir) + "/index"
		} else {
			_ = os.Remove(dir)
		}
	}
	// If even moving the lock failed, it is the only recovery copy.
	tx.lock = ""
	return &gitPartialWrite{commitHash: tx.commitHash, recovery: recovery}
}

// Git's writer lock also serializes sibling sessions in the same repository
// and ordinary external Git writers. Work on a copy and publish only on success.
// Never unlink a lock owned by a different writer.
func withGitIndex(ctx context.Context, dir string, publish bool, apply func(*gitIndexTxn) error) error {
	out, err := runGitCmd(ctx, dir, "rev-parse", "--path-format=absolute", "--git-path", "index")
	if err != nil {
		return err
	}
	index := filepath.FromSlash(strings.TrimRight(out, "\r\n"))
	if !filepath.IsAbs(index) {
		return errGitReview
	}
	tx := &gitIndexTxn{index: index, lock: index + ".lock"}
	f, err := os.OpenFile(tx.lock, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0666)
	if err != nil {
		if os.IsExist(err) {
			return fmt.Errorf("Git 暂存区正被使用。%w", errGitReview)
		}
		return err
	}
	// Do not defer removal after a successful rename: by then the same
	// filename may already belong to a new Git process.
	defer func() {
		tx.unreserve()
		if tx.lock != "" {
			_ = os.Remove(tx.lock)
		}
	}()
	if publish {
		src, openErr := os.Open(index)
		if openErr == nil {
			_, err = io.Copy(f, src)
			_ = src.Close()
		} else if !os.IsNotExist(openErr) {
			err = openErr
		}
	}
	if closeErr := f.Close(); err == nil {
		err = closeErr
	}
	if err != nil {
		return err
	}
	if err := apply(tx); err != nil || !publish {
		return err
	}
	return tx.publish()
}

// Return the first regular file blocking a descendant. A symlink, unavailable
// component or other special file can never be treated as a missing directory.
func gitBlockingParent(root *os.Root, name string) (string, error) {
	for i, c := range name {
		if c != '/' {
			continue
		}
		info, err := root.Lstat(filepath.FromSlash(name[:i]))
		if os.IsNotExist(err) {
			return "", nil
		}
		if err != nil {
			return "", err
		}
		if info.Mode().IsRegular() {
			return name[:i], nil
		}
		if !info.IsDir() {
			return "", errGitOverlap
		}
	}
	return "", nil
}

func gitParentIsFile(root *os.Root, name string) bool {
	p, err := gitBlockingParent(root, name)
	return err == nil && p != ""
}

func discardReviewedGitFile(ctx context.Context, dir string, file GitFileChange, current func() bool) error {
	if file.Status == "A" || file.Status == "R" {
		return fmt.Errorf("暂存的新增或重命名文件请在 Git 中处理，未更改文件或暂存区")
	}
	root, err := os.OpenRoot(dir)
	if err != nil {
		return err
	}
	defer root.Close()
	name := filepath.FromSlash(file.Path)
	validate := func() error {
		if _, err := reviewedGitFile(ctx, dir, file.Path, file.Version, file.Untracked); err != nil {
			return err
		}
		if parent, err := gitBlockingParent(root, file.Path); err != nil || parent != "" {
			return errGitOverlap
		}
		info, err := root.Lstat(name)
		if file.Status == "D" {
			if !os.IsNotExist(err) {
				return errGitOverlap
			}
		} else if err != nil || !info.Mode().IsRegular() {
			return errGitReview
		}
		if ctx.Err() != nil || !current() {
			return errGitReview
		}
		return nil
	}
	return withGitIndex(ctx, dir, !file.Untracked, func(tx *gitIndexTxn) error {
		index := tx.lock
		path := file.prefix + file.Path
		if err := checkGitIndexScope(ctx, dir, map[string]bool{path: true}); err != nil {
			return err
		}
		if file.Untracked {
			// If the old directory was already staged for deletion there
			// may be no index entry left to reveal the replacement.
			if file.head != "(initial)" {
				names, err := runGitCmd(ctx, dir, "ls-tree", "--full-tree", "-r", "--name-only", "-z", file.head)
				if err != nil {
					return err
				}
				for name := range strings.SplitSeq(names, "\x00") {
					if name == path || strings.HasPrefix(name, path+"/") || strings.HasPrefix(path, name+"/") {
						return errGitOverlap
					}
				}
			}
			if err := validate(); err != nil {
				return err
			}
			return root.Remove(name)
		}
		// Prepare the index without touching the working tree. In particular,
		// never let checkout HEAD silently remove an untracked ancestor.
		if _, err := runGitIndex(ctx, dir, index, nil, "--literal-pathspecs", "restore", "--staged", "--source="+file.head, "--", file.Path); err != nil {
			return err
		}
		if err := validate(); err != nil {
			return err
		}
		if err := tx.reserve(); err != nil {
			return err
		}
		args := []string{"checkout-index", "-u"}
		if file.Status != "D" {
			args = append(args, "--force")
		}
		// Once publication starts, a disconnect must not split the file
		// update from the index. runGitIndex still enforces its own timeout.
		_, err := runGitIndex(context.WithoutCancel(ctx), dir, index, nil, append(args, "--", file.Path)...)
		return err
	})
}

// A file at a/b excludes both a and a/b/c, even when those names are staged
// only, ignored on disk or above a nested project. Check the entire index.
func checkGitIndexScope(ctx context.Context, dir string, selected map[string]bool) error {
	rows, err := runGitCmd(ctx, dir, "ls-files", "--stage", "--full-name", "-z", "--", ":/")
	if err != nil {
		return err
	}
	ancestors := map[string]bool{}
	for name := range selected {
		for i, c := range name {
			if c == '/' {
				ancestors[name[:i]] = true
			}
		}
	}
	for row := range strings.SplitSeq(rows, "\x00") {
		if row == "" {
			continue
		}
		fields, name, ok := strings.Cut(row, "\t")
		if !ok || !strings.HasSuffix(fields, " 0") {
			return errGitReview
		}
		if selected[name] {
			continue
		}
		if ancestors[name] {
			return errGitOverlap
		}
		for i, c := range name {
			if c == '/' && selected[name[:i]] {
				return errGitOverlap
			}
		}
	}
	return nil
}

func commitGitIndex(ctx context.Context, dir, msg string, files []GitFileChange, current func() bool) (string, error) {
	tmp, err := os.MkdirTemp("", "meshdesk-commit-")
	if err != nil {
		return "", err
	}
	defer os.RemoveAll(tmp)
	candidate := filepath.Join(tmp, "index")
	selection := map[string]bool{}
	var paths strings.Builder
	for _, file := range files {
		for _, name := range []string{file.Path, file.OriginalPath} {
			if name != "" {
				selection[file.prefix+name] = true
				paths.WriteString(name)
				paths.WriteByte(0)
			}
		}
	}
	head := files[0].head
	if head == "(initial)" {
		head = "--empty"
	}
	var hash string
	err = withGitIndex(ctx, dir, true, func(tx *gitIndexTxn) error {
		index := tx.lock
		if err := checkGitOperation(filepath.Dir(index)); err != nil {
			return err
		}
		if err := checkGitIndexScope(ctx, dir, selection); err != nil {
			return err
		}
		root, err := os.OpenRoot(dir)
		if err != nil {
			return err
		}
		defer root.Close()
		for _, file := range files {
			parent, err := gitBlockingParent(root, file.Path)
			if err != nil || parent != "" && !selection[file.prefix+parent] {
				return errGitOverlap
			}
		}
		if _, err := runGitIndex(ctx, dir, candidate, nil, "read-tree", head); err != nil {
			return err
		}
		if _, err := runGitIndex(ctx, dir, candidate, strings.NewReader(paths.String()), "--literal-pathspecs", "add", "-A", "--pathspec-from-file=-", "--pathspec-file-nul"); err != nil {
			return err
		}
		if err := projectGitSelection(ctx, dir, candidate, index, files[0].head, selection); err != nil {
			return err
		}
		hash, err = tx.commitGitTree(ctx, dir, candidate, files[0].head, msg, current)
		return err
	})
	if err == nil {
		if short, shortErr := runGitIndex(ctx, dir, candidate, nil, "rev-parse", "--short", hash); shortErr == nil {
			hash = strings.TrimSpace(short)
		}
		// Notification runs after publication without holding index.lock.
		// As with git commit, it cannot roll back a successful commit.
		_, _ = runGitIndex(ctx, dir, candidate, nil, "hook", "run", "--ignore-missing", "post-commit")
	}
	return hash, err
}

// A normal git commit lets pre-commit hooks change its index after inspection.
// Run the hooks against the private index, then require the exact same tree.
// Only an immutable commit object and a compare-and-swap of HEAD can publish it.
func (tx *gitIndexTxn) commitGitTree(ctx context.Context, dir, candidate, base, msg string, current func() bool) (string, error) {
	git := func(args ...string) (string, error) {
		out, err := runGitIndex(ctx, dir, candidate, nil, args...)
		return strings.TrimSpace(out), err
	}
	tree, err := git("write-tree")
	if err != nil {
		return "", err
	}
	message := filepath.Join(filepath.Dir(candidate), "COMMIT_EDITMSG")
	if err := os.WriteFile(message, []byte(msg+"\n"), 0600); err != nil {
		return "", err
	}
	for _, hook := range [][]string{
		{"pre-commit"},
		{"prepare-commit-msg", "--", filepath.ToSlash(message), "message"},
		{"commit-msg", "--", filepath.ToSlash(message)},
	} {
		if _, err := git(append([]string{"hook", "run", "--ignore-missing"}, hook...)...); err != nil {
			return "", err
		}
	}
	if actual, err := git("write-tree"); err != nil || actual != tree {
		return "", fmt.Errorf("提交钩子修改了已确认的文件。%w", errGitReview)
	}
	if b, err := os.ReadFile(message); err != nil || len(strings.TrimSpace(string(b))) == 0 {
		return "", fmt.Errorf("无法读取提交说明或说明为空")
	}
	args := []string{"commit-tree", tree, "-F", message}
	if base == "(initial)" {
		base = strings.Repeat("0", len(tree))
	} else {
		args = append(args, "-p", base)
	}
	// commit-tree, unlike git commit, does not honor commit.gpgSign by default.
	sign, err := git("config", "--type=bool", "--default=false", "--get", "commit.gpgSign")
	if err != nil {
		return "", err
	}
	if sign == "true" {
		args = append(args, "-S")
	}
	hash, err := git(args...)
	if err != nil {
		return "", err
	}
	if !current() || ctx.Err() != nil {
		return "", errGitReview
	}
	// Hooks run against the candidate index and can change Git state.
	if err := checkGitOperation(filepath.Dir(tx.index)); err != nil {
		return "", err
	}
	if err := tx.reserve(); err != nil {
		return "", err
	}
	title, _, _ := strings.Cut(msg, "\n")
	if _, err := runGitIndex(context.WithoutCancel(ctx), dir, candidate, nil, "update-ref", "-m", "commit: "+title, "HEAD", hash, base); err != nil {
		return "", err
	}
	tx.commitHash = hash
	return hash, nil
}

// Even literal pathspecs recurse into directories. Compare every actual delta
// (including deletions and both sides of renames) before publishing anything.
// Project only those exact blob IDs onto the copy of the user's index.
func projectGitSelection(ctx context.Context, dir, candidate, index, base string, selected map[string]bool) error {
	// Compare against the reviewed parent, not a possibly newer HEAD. Derive
	// the empty tree in the repository's object format for an unborn branch.
	if base == "(initial)" {
		empty, err := runGitIndex(ctx, dir, candidate, strings.NewReader(""), "hash-object", "-t", "tree", "-w", "--stdin")
		if err != nil {
			return err
		}
		base = strings.TrimSpace(empty)
	}
	// A directory can contain an embedded repository that git add records
	// as a gitlink. User diff preferences must never hide that extra entry.
	raw, err := runGitIndex(ctx, dir, candidate, nil, "diff", "--cached", "--raw", "--no-abbrev",
		"--no-renames", "--no-relative", "--ignore-submodules=none", "--no-ext-diff", "--no-textconv", "-z", base, "--")
	if err != nil {
		return err
	}
	var remove, add strings.Builder
	for raw != "" {
		meta, rest, ok := strings.Cut(raw, "\x00")
		name, next, found := strings.Cut(rest, "\x00")
		fields := strings.Fields(meta)
		if !ok || !found || len(fields) != 5 || !selected[name] {
			return errGitOverlap
		}
		switch fields[0] {
		case ":000000", ":100644", ":100755":
		default:
			return errGitReview
		}
		delete(selected, name)
		switch fields[1] {
		case "000000":
			fmt.Fprintf(&remove, "0 %s\t%s\x00", fields[3], name)
		case "100644", "100755":
			fmt.Fprintf(&add, "%s %s\t%s\x00", fields[1], fields[3], name)
		default:
			return errGitReview
		}
		raw = next
	}
	if len(selected) != 0 {
		return errGitReview
	}
	info, err := os.Stat(index)
	if err != nil {
		return err
	}
	if info.Size() == 0 {
		// No pre-existing index to preserve for an initial commit.
		b, err := os.ReadFile(candidate)
		if err != nil {
			return err
		}
		return os.WriteFile(index, b, 0600)
	}
	_, err = runGitIndex(ctx, dir, index, strings.NewReader(remove.String()+add.String()), "update-index", "-z", "--index-info")
	return err
}
