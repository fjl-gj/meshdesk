package server

import (
	"context"
	"encoding/json"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/e2ee"
)

// Existing direct Git tests select from a fresh listing, just like the clients.
func commitGitChanges(ctx context.Context, dir, message string, paths []string, stageAll bool) (string, error) {
	versions := map[string]string{}
	for _, file := range gitSnapshot(ctx, dir, nil).Files {
		if stageAll || slices.Contains(paths, file.Path) {
			versions[file.Path] = file.Version
		}
	}
	files, err := gitSelection(ctx, dir, paths, stageAll, versions)
	if err != nil {
		return "", err
	}
	return commitReviewedGitChanges(ctx, dir, message, files, func() bool { return true })
}

func discardGitFile(ctx context.Context, dir, path string, untracked bool) error {
	for _, file := range gitSnapshot(ctx, dir, map[string]bool{path: true}).Files {
		if file.Path == path {
			current, err := reviewedGitFile(ctx, dir, path, file.Version, untracked)
			if err != nil {
				return err
			}
			return discardReviewedGitFile(ctx, dir, current, func() bool { return true })
		}
	}
	return errGitReview
}

func gitTestVersion(t *testing.T, dir, path string) string {
	t.Helper()
	for _, row := range gitSnapshot(t.Context(), dir, map[string]bool{path: true}).Files {
		if row.Path == path && row.Version != "" {
			return row.Version
		}
	}
	t.Fatalf("missing version for %q", path)
	return ""
}

// A replacement checkout can have the same branch, HEAD, deleted paths and
// copied files (including timestamps). A review belongs to the old checkout.
func TestProjectGitWorktreeFileReview(t *testing.T) {
	runGitTxnClients(t, func(t *testing.T, base *gitTxnFixture) {
		add := func() string {
			t.Helper()
			tree, err := base.s.createWorkspaceTree(t.Context(), base.dir, "topic")
			if err != nil {
				t.Fatal(err)
			}
			return tree.Path
		}
		dir := add()
		id := base.s.store.Create("codex", "fixture", dir, "").ID
		d, _ := base.s.loadAnySession(id)
		g := gitTxnFixture{t, dir, base.s, base.mobile, id, &promptTarget{"codex", dir, d.OriginForm, id, "control"}}
		const draft = "draft.txt"
		prepare := func() (string, string) {
			t.Helper()
			g.write(draft, "draft\n")
			stamp := time.Unix(1700000000, 0)
			if err := os.Chtimes(filepath.Join(dir, draft), stamp, stamp); err != nil {
				t.Fatal(err)
			}
			if err := os.Remove(filepath.Join(dir, "main.txt")); err != nil {
				t.Fatal(err)
			}
			return gitTestVersion(t, dir, draft), gitTestVersion(t, dir, "main.txt")
		}
		oldDraft, oldDeletion := prepare()
		// Capture identity eagerly: on Windows os.SameFile can look up both
		// directory IDs by name after the replacement has already happened.
		first := worktreeFileID(dir, true)
		g.git("switch", "--detach")
		base.git("worktree", "move", dir, dir+"-saved")
		if add() != dir || first == "" || worktreeFileID(dir, true) == first {
			t.Fatal("expected a distinct checkout at the same path")
		}
		draftVersion, deletion := prepare()
		before := g.state()
		if got := g.discard(draft, oldDraft, true); got != 409 {
			t.Errorf("discard with old review: %d", got)
		}
		if got := g.commit(map[string]string{"main.txt": oldDeletion}, "main.txt"); got != 409 {
			t.Errorf("commit with old review: %d", got)
		}
		if g.state() != before {
			t.Fatal("stale operation changed the replacement checkout")
		}
		g.check(draft, "draft\n")
		if g.discard(draft, draftVersion, true) != 200 ||
			g.commit(map[string]string{"main.txt": deletion}, "main.txt") != 200 {
			t.Fatal("fresh reviews should allow both operations")
		}
	})
}

// Exercise both HTTP adapters, including mobile request and response encryption.
// Keep Git's test-only config in the outer non-parallel test.
func TestProjectGitReview(t *testing.T) {
	for _, client := range []string{"desktop", "mobile"} {
		dir := canonicalDir(initTempGitRepo(t))
		t.Run(client, func(t *testing.T) {
			t.Parallel()
			testGitReview(t, dir, client == "mobile")
		})
	}
}

func TestProjectGitReviewProjectScope(t *testing.T) {
	first, second := initTempGitRepo(t), t.TempDir()
	if _, err := runGitCmd(t.Context(), first, "clone", "--local", "--no-hardlinks", first, second); err != nil {
		t.Fatal(err)
	}
	const name = "同名 [1].txt"
	// The clone has exactly the same branch, HEAD, path and file bytes.
	ts := time.Unix(1700000000, 0)
	for _, dir := range []string{first, second} {
		path := filepath.Join(dir, name)
		if err := os.WriteFile(path, []byte("local"), 0600); err != nil {
			t.Fatal(err)
		}
		if err := os.Chtimes(path, ts, ts); err != nil {
			t.Fatal(err)
		}
	}
	version := gitTestVersion(t, first, name)
	if version == gitTestVersion(t, second, name) {
		t.Fatal("version did not bind the reviewed project")
	}
	if _, err := reviewedGitFile(t.Context(), second, name, version, true); err != errGitReview {
		t.Fatalf("cross-project discard returned %v", err)
	}
	if _, err := os.Stat(filepath.Join(second, name)); err != nil {
		t.Fatal(err)
	}
}

func testGitReview(t *testing.T, dir string, mobile bool) {
	s, _, _, _, _ := newPolicyFixture(t)
	s.allowedDirs = []string{dir}
	id := s.store.Create("codex", "review", dir, "").ID
	d, ok := s.loadAnySession(id)
	if !ok {
		t.Fatal("missing fixture")
	}
	target := &promptTarget{"codex", dir, d.OriginForm, id, "control"}
	write := func(name, content string) {
		t.Helper()
		if err := os.WriteFile(filepath.Join(dir, name), []byte(content), 0600); err != nil {
			t.Fatal(err)
		}
	}
	checkFile := func(name, content string) {
		t.Helper()
		data, err := os.ReadFile(filepath.Join(dir, name))
		if err != nil || string(data) != content {
			t.Fatalf("%q: got %q, %v, want %q", name, data, err, content)
		}
	}
	git := func(args ...string) string {
		t.Helper()
		out, err := runGitCmd(t.Context(), dir, args...)
		if err != nil {
			t.Fatal(args, err)
		}
		return strings.TrimRight(out, "\r\n")
	}
	status := func() map[string]GitFileChange {
		t.Helper()
		r := policyRequest(s, mobile, "GET", id+"/git/status")
		if r.Code != 200 {
			t.Fatalf("status: %d", r.Code)
		}
		raw := r.Body.Bytes()
		if mobile {
			var envelope e2ee.Envelope
			if err := json.Unmarshal(raw, &envelope); err != nil {
				t.Fatal(err)
			}
			var err error
			raw, err = e2ee.Decrypt(make([]byte, 32), envelope, []byte("fixture"))
			if err != nil {
				t.Fatal(err)
			}
		}
		var st GitStatusResult
		if err := json.Unmarshal(raw, &st); err != nil {
			t.Fatal(err)
		}
		rows := map[string]GitFileChange{}
		for _, row := range st.Files {
			if row.Version == "" {
				t.Fatalf("missing version: %+v", row)
			}
			rows[row.Path] = row
		}
		return rows
	}
	post := func(action string, payload any, want int) {
		t.Helper()
		if got := postGitFixture(t, s, mobile, id, "git/"+action, payload); got != want {
			t.Fatalf("%s: got %d, want %d, payload %+v", action, got, want, payload)
		}
	}
	discard := func(row GitFileChange, want int) {
		t.Helper()
		post("discard", discardRequest{Path: row.Path, Untracked: row.Untracked, Version: row.Version, ExpectedTarget: target}, want)
	}
	commit := func(row GitFileChange, all bool, want int) {
		t.Helper()
		body := commitRequest{Message: "review", Versions: map[string]string{row.Path: row.Version}, StageAll: all, ExpectedTarget: target}
		if !all {
			body.Paths = []string{row.Path}
		}
		post("commit", body, want)
	}
	preview := func(row GitFileChange, want int) {
		t.Helper()
		if mobile {
			post("diff", row, want)
			return
		}
		q := url.Values{"path": {row.Path}}
		if row.Untracked {
			q.Set("untracked", "1")
		}
		if row.Version != "" {
			q.Set("version", row.Version)
		}
		if got := policyRequest(s, false, "GET", id+"/git/diff?"+q.Encode()).Code; got != want {
			t.Fatalf("preview: got %d want %d", got, want)
		}
	}

	// A path copied from the list must never trim to a neighboring file.
	write("draft.txt", "old")
	write(" draft.txt", "selected")
	rows := status()
	spaced, draft := rows[" draft.txt"], rows["draft.txt"]
	if spaced.Path == "" || !draft.Untracked {
		t.Fatalf("missing listed names: %+v", rows)
	}
	preview(spaced, 200)
	discard(spaced, 200)
	if _, err := os.Stat(filepath.Join(dir, spaced.Path)); !os.IsNotExist(err) {
		t.Fatal("selected file not removed")
	}
	checkFile(draft.Path, "old")

	// Older clients may read. Neither an absent version nor a forged
	// untracked flag gives permission to remove or commit another version.
	preview(GitFileChange{Path: draft.Path, Untracked: true}, 200)
	preview(GitFileChange{Path: ".git/HEAD", Untracked: true}, 409)
	post("discard", map[string]any{"path": draft.Path, "untracked": true}, 409)
	post("commit", map[string]any{"message": "legacy", "stageAll": true}, 409)
	wrong := draft
	wrong.Untracked = false
	discard(wrong, 409)
	info, err := os.Stat(filepath.Join(dir, draft.Path))
	if err != nil {
		t.Fatal(err)
	}
	unlock, ok := s.acquireWriter(t.Context(), newWriterFixture(dir))
	if !ok {
		t.Fatal("writer")
	}
	discard(draft, 409)
	checkFile(draft.Path, "old")
	write(draft.Path, "new")
	if err := os.Chtimes(filepath.Join(dir, draft.Path), info.ModTime(), info.ModTime()); err != nil {
		t.Fatal(err)
	}
	unlock()
	preview(draft, 409)
	discard(draft, 409)
	commit(draft, false, 409)
	checkFile(draft.Path, "new")
	if got := git("diff", "--cached", "--name-only"); got != "" {
		t.Fatalf("stale commit staged %q", got)
	}

	// A retry after the previous writer committed the untracked file
	// and edited it again must also fail, leaving its new contents intact.
	draft = status()[draft.Path]
	unlock, ok = s.acquireWriter(t.Context(), newWriterFixture(dir))
	if !ok {
		t.Fatal("second writer")
	}
	discard(draft, 409)
	git("add", draft.Path)
	git("commit", "-m", "tracked")
	write(draft.Path, "new edits after preview")
	unlock()
	discard(draft, 409)
	checkFile(draft.Path, "new edits after preview")
	if git("show", ":draft.txt") != "new" {
		t.Fatal("index changed during stale discard")
	}

	// Stage-all is a complete reviewed set, never a wildcard. A selected
	// commit, however, ignores another unselected path's changes.
	tracked := status()[draft.Path]
	if tracked.Untracked || tracked.Path == "" {
		t.Fatal("expected tracked row")
	}
	write(spaced.Path, "only selected")
	commit(tracked, true, 409)
	post("commit", commitRequest{Message: "review", Paths: []string{draft.Path}, Versions: map[string]string{draft.Path: tracked.Version, spaced.Path: spaced.Version}}, 409)
	commit(status()[spaced.Path], false, 200)
	if git("show", "HEAD: draft.txt") != "only selected" || git("show", "HEAD:draft.txt") != "new" {
		t.Fatal("committed trimmed neighbor")
	}
	discard(tracked, 409) // HEAD advanced, same working file.
	checkFile(draft.Path, "new edits after preview")
	discard(status()[draft.Path], 200)
	checkFile(draft.Path, "new")

	// Stage a different blob without changing HEAD, XY, file bytes, size,
	// mode or timestamp. A worktree-only fingerprint would miss this.
	write(draft.Path, "first stage")
	git("add", draft.Path)
	write(draft.Path, "working changes")
	partial := status()[draft.Path]
	info, err = os.Stat(filepath.Join(dir, draft.Path))
	if err != nil {
		t.Fatal(err)
	}
	write(draft.Path, "second stage")
	git("add", draft.Path)
	write(draft.Path, "working changes")
	if err := os.Chtimes(filepath.Join(dir, draft.Path), info.ModTime(), info.ModTime()); err != nil {
		t.Fatal(err)
	}
	discard(partial, 409)
	commit(partial, false, 409)
	checkFile(draft.Path, "working changes")
	if git("show", ":draft.txt") != "second stage" {
		t.Fatal("stale request modified index")
	}
	discard(status()[draft.Path], 200)

	// Staged additions and rename destinations have no HEAD path to
	// restore. A rejected discard cannot unstage or move the files.
	write("added.txt", "staged")
	git("add", "added.txt")
	git("mv", "main.txt", "moved.txt")
	rows = status()
	added, moved := rows["added.txt"], rows["moved.txt"]
	if added.Status != "A" || moved.Status != "R" || moved.OriginalPath != "main.txt" {
		t.Fatalf("expected one rename and one addition: %+v", rows)
	}
	index := git("write-tree")
	before := git("status", "--porcelain")
	discard(added, 400)
	discard(moved, 400)
	if index != git("write-tree") || before != git("status", "--porcelain") {
		t.Fatal("failed discard changed index or worktree")
	}
	checkFile(added.Path, "staged")
	checkFile(moved.Path, "v1\n")

	// Git may list an addition and a deletion separately. The older
	// combined row is stale; selecting just A cannot implicitly include D.
	git("config", "status.renames", "false")
	commit(moved, false, 409)
	rows = status()
	if rows["main.txt"].Status != "D" || rows["moved.txt"].Status != "A" || rows["moved.txt"].OriginalPath != "" {
		t.Fatalf("expected separate rows: %+v", rows)
	}
	commit(rows["moved.txt"], false, 200)
	if git("show", "HEAD:main.txt") != "v1" || git("show", "HEAD:moved.txt") != "v1" || git("diff", "--cached", "--name-only") != "added.txt\nmain.txt" {
		t.Fatal("included unchecked staged changes")
	}

	// A nested project must not sweep its sibling's staged or unstaged changes.
	nested := filepath.Join(dir, "project")
	if err := os.Mkdir(nested, 0700); err != nil {
		t.Fatal(err)
	}
	write("project/draft.txt", "nested")
	write("added.txt", "unstaged")
	id = s.store.Create("codex", "nested", nested, "").ID
	d, ok = s.loadAnySession(id)
	if !ok {
		t.Fatal("missing nested fixture")
	}
	target = &promptTarget{"codex", nested, d.OriginForm, id, "control"}
	rows = status()
	if len(rows) != 1 || rows["draft.txt"].Path == "" {
		t.Fatalf("unscoped status %+v", rows)
	}
	commit(rows["draft.txt"], true, 200)
	if git("show", "HEAD:main.txt") != "v1" || git("show", ":added.txt") != "staged" || git("show", "HEAD:project/draft.txt") != "nested" {
		t.Fatal("sibling changed")
	}
	checkFile("added.txt", "unstaged")
}
