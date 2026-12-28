package server

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
)

var errGitReview = errors.New("文件版本或选择范围已变化，请刷新 Git 列表后重新确认；旧版客户端请先升级")

// Paths and Git objects can all be identical after a checkout is recreated.
// Include the project's directory and private Git registration in every
// file review, even for deletions where there is no file left to identify.
func gitReviewScope(project, admin string) string {
	dirID := worktreeFileID(project, true)
	adminID := worktreeFileID(admin, true)
	headID := worktreeFileID(filepath.Join(admin, "HEAD"), false)
	if dirID == "" || adminID == "" || headID == "" {
		return ""
	}
	return strings.Join([]string{pathKey(project), dirID, adminID, headID}, "\x00")
}

// Read the same NUL-delimited status for the list and for mutation checks.
// Porcelain v2 gives the staged blob, modes and the actual rename pair shown
// by status, without guessing additional renames via a separate diff.
func gitSnapshot(ctx context.Context, dir string, wanted map[string]bool) GitStatusResult {
	res := GitStatusResult{Workdir: dir, Files: []GitFileChange{}}
	if strings.TrimSpace(dir) == "" {
		return res
	}
	location, err := runGitCmd(ctx, dir, "rev-parse", "--absolute-git-dir", "--show-prefix")
	admin, prefix, ok := strings.Cut(location, "\n")
	if err != nil || !ok {
		return res
	}
	admin = filepath.FromSlash(strings.TrimSuffix(admin, "\r"))
	prefix = strings.TrimRight(prefix, "\r\n")
	project := canonicalDir(dir)
	scope := gitReviewScope(project, admin)
	raw, err := runGitCmd(ctx, dir, "--no-optional-locks", "status", "--porcelain=v2", "--branch", "--no-ahead-behind", "-z", "-uall", "--", ".")
	if err != nil {
		return res
	}
	res.IsGitRepo = true
	root, err := os.OpenRoot(dir)
	if err != nil {
		return res
	}
	defer root.Close()
	seen := make(map[string]int)
	rows := strings.Split(raw, "\x00")
	for i := 0; i < len(rows); i++ {
		record := rows[i]
		if len(record) < 2 {
			continue
		}
		var xy, name, original string
		supported := true
		switch record[0] {
		case '#':
			if v, ok := strings.CutPrefix(record, "# branch.oid "); ok {
				res.head = v
			}
			if v, ok := strings.CutPrefix(record, "# branch.head "); ok {
				res.Branch = v
			}
			continue
		case '?':
			xy, name = "??", record[2:]
		case '1', '2', 'u':
			n := 9
			if record[0] == '2' {
				n = 10
			}
			if record[0] == 'u' {
				n = 11
			}
			fields := strings.SplitN(record, " ", n)
			if len(fields) != n {
				continue
			}
			xy, name = fields[1], fields[n-1]
			supported = record[0] != 'u' && fields[2] == "N..." && !strings.Contains(xy, "T")
			if record[0] == '2' {
				i++
				if i >= len(rows) {
					continue
				}
				if strings.Contains(xy, "R") {
					if !strings.HasPrefix(rows[i], prefix) {
						continue
					}
					original = strings.TrimPrefix(rows[i], prefix)
				}
			}
		default:
			continue
		}
		if !strings.HasPrefix(name, prefix) {
			continue
		}
		file := GitFileChange{Path: strings.TrimPrefix(name, prefix), OriginalPath: original, Status: "M", Untracked: xy == "??"}
		file.head, file.prefix = res.head, prefix
		switch {
		case file.Untracked:
			file.Status = "?"
		case original != "":
			file.Status = "R"
		case strings.Contains(xy, "A"):
			file.Status = "A"
		case strings.Contains(xy, "D"):
			file.Status = "D"
		}
		// A staged deletion followed by an untracked file with the same
		// name cannot be unambiguously represented by a path selection.
		if prev, ok := seen[file.Path]; ok {
			res.Files[prev].Version = ""
			supported = false
		}
		if supported && scope != "" && res.head != "" && (wanted == nil || wanted[file.Path]) {
			file.Version = gitFileVersion(ctx, root, scope, res.head, res.Branch, record, file)
		}
		seen[file.Path] = len(res.Files)
		res.Files = append(res.Files, file)
	}
	if len(res.Files) > 0 && scope != gitReviewScope(project, admin) {
		for i := range res.Files {
			res.Files[i].Version = ""
		}
	}
	return res
}

// An empty version makes the row read-only. Hash the actual bytes, not just
// timestamps or Git's XY flags: another writer can change a dirty file in place.
func gitFileVersion(ctx context.Context, root *os.Root, project, head, branch, record string, file GitFileChange) string {
	if !exactGitPath(file.Path) {
		return ""
	}
	if from := file.OriginalPath; from != "" {
		if !exactGitPath(from) {
			return ""
		}
		if _, err := root.Lstat(filepath.FromSlash(from)); !os.IsNotExist(err) {
			return ""
		}
	}
	h := sha256.New()
	fmt.Fprintf(h, "%s\x00%s\x00%s\x00%s\x00%s\x00", project, head, branch, record, file.OriginalPath)
	name := filepath.FromSlash(file.Path)
	before, err := root.Lstat(name)
	// A deletion can be one half of a reviewed file/directory replacement.
	// Windows returns ENOENT for a child of a file, Unix returns ENOTDIR.
	if file.Status == "D" && (os.IsNotExist(err) || err == nil && before.IsDir() || gitParentIsFile(root, file.Path)) {
		return hex.EncodeToString(h.Sum(nil))
	}
	if err != nil || !before.Mode().IsRegular() || file.Status == "D" || ctx.Err() != nil {
		return ""
	}
	f, err := root.Open(name)
	if err != nil {
		return ""
	}
	defer f.Close()
	fmt.Fprintf(h, "%d\x00%d\x00%d\x00", before.Size(), before.Mode(), before.ModTime().UnixNano())
	if n, err := io.Copy(h, f); err != nil || n != before.Size() || ctx.Err() != nil {
		return ""
	}
	after, err := root.Lstat(name)
	if err != nil || !os.SameFile(before, after) || !before.ModTime().Equal(after.ModTime()) || before.Mode() != after.Mode() || before.Size() != after.Size() {
		return ""
	}
	return hex.EncodeToString(h.Sum(nil))
}

// A caller may commit only the exact rows it reviewed. Stage-all must match
// the complete current listing, even when another task created a new file.
func gitSelection(ctx context.Context, dir string, paths []string, stageAll bool, versions map[string]string) ([]GitFileChange, error) {
	if len(versions) == 0 || stageAll == (len(paths) > 0) {
		return nil, errGitReview
	}
	var wanted map[string]bool
	if !stageAll {
		wanted = make(map[string]bool, len(paths))
		for _, name := range paths {
			if !exactGitPath(name) || wanted[name] {
				return nil, errGitReview
			}
			wanted[name] = true
		}
	}
	var selected []GitFileChange
	for _, file := range gitSnapshot(ctx, dir, wanted).Files {
		if !stageAll && !wanted[file.Path] {
			continue
		}
		if file.Version == "" || versions[file.Path] != file.Version {
			return nil, errGitReview
		}
		selected = append(selected, file)
	}
	if (!stageAll && len(selected) != len(paths)) || len(selected) != len(versions) {
		return nil, errGitReview
	}
	return selected, nil
}

func reviewedGitFile(ctx context.Context, dir, path, version string, untracked bool) (GitFileChange, error) {
	if version == "" {
		return GitFileChange{}, errGitReview
	}
	files, err := gitSelection(ctx, dir, []string{path}, false, map[string]string{path: version})
	if err != nil || files[0].Untracked != untracked {
		return GitFileChange{}, errGitReview
	}
	return files[0], nil
}
