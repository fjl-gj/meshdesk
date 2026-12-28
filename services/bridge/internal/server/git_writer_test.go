package server

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/e2ee"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
)

func postGitFixture(t *testing.T, s *Server, mobile bool, id, action string, payload any) int {
	t.Helper()
	body, err := json.Marshal(payload)
	if err != nil {
		t.Fatal(err)
	}
	w := httptest.NewRecorder()
	if !mobile {
		req := httptest.NewRequest("POST", "/local/sessions/"+id+"/"+action, bytes.NewReader(body))
		s.handleLocalSessionsRoute(w, req)
		if w.Code != 200 {
			t.Logf("desktop %s HTTP %d: %s", action, w.Code, w.Body.String())
		}
		return w.Code
	}
	key, aad := make([]byte, 32), []byte("fixture")
	enc, err := e2ee.Encrypt(key, body, aad)
	if err != nil {
		t.Fatal(err)
	}
	raw, _ := json.Marshal(enc)
	req := httptest.NewRequest("POST", "/api/v1/sessions/"+id+"/"+action, bytes.NewReader(raw))
	ctx := context.WithValue(req.Context(), ctxSharedKey, key)
	ctx = context.WithValue(ctx, ctxReqAAD, aad)
	s.mux.ServeHTTP(w, req.WithContext(ctx))
	if w.Code != 200 {
		var envelope e2ee.Envelope
		if json.Unmarshal(w.Body.Bytes(), &envelope) == nil {
			if response, err := e2ee.Decrypt(key, envelope, aad); err == nil {
				t.Logf("mobile %s HTTP %d: %s", action, w.Code, response)
			}
		}
	}
	return w.Code
}

func TestProjectGitUnconfirmedWriter(t *testing.T) {
	s, _, _, _, _ := newPolicyFixture(t)
	dir := canonicalDir(initTempGitRepo(t))
	s.allowedDirs = []string{dir}
	p := &codexWriterFixture{entered: make(chan string, 2), done: make(chan struct{})}
	p.result = provider.ErrCodexStopUnconfirmed
	s.registry = provider.NewRegistry(p)
	id := s.store.Create("codex", "first", dir, "").ID
	other := s.store.Create("codex", "other", dir, "").ID
	s.SetSessionPermissionMode(id, "full_access")
	d, _ := s.loadAnySession(id)
	r, _, _ := s.dispatchChatTurn(id, d, p, dir, "first", "", "", "mobile", nil, nil, "owner")
	if r == nil || r.required != control {
		t.Fatal("no writer")
	}
	defer r.cancel()
	select {
	case mode := <-p.entered:
		if mode != "full_access" {
			t.Fatal(mode)
		}
	case <-time.After(8 * time.Second):
		t.Fatal("no initial writer")
	}
	check := func(held bool) {
		t.Helper()
		want := 200
		if held {
			want = 409
		}
		for i, client := range []string{"pc", "mobile"} {
			name := "scratch-" + client + ".txt"
			path := filepath.Join(dir, name)
			if err := os.WriteFile(path, []byte(client), 0600); err != nil {
				t.Fatal(err)
			}
			discard := map[string]any{"path": name, "untracked": true, "version": gitTestVersion(t, dir, name)}
			if got := postGitFixture(t, s, i == 1, other, "git/discard", discard); got != want {
				t.Fatalf("%s discard status=%d want %d", client, got, want)
			}
			if _, err := os.Stat(path); (held && err != nil) || (!held && !os.IsNotExist(err)) {
				t.Fatalf("%s held=%v file status=%v", client, held, err)
			}
			if err := os.WriteFile(filepath.Join(dir, "main.txt"), []byte(client), 0600); err != nil {
				t.Fatal(err)
			}
			commit := map[string]any{"message": "fixture", "paths": []string{"main.txt"}, "versions": map[string]string{"main.txt": gitTestVersion(t, dir, "main.txt")}}
			if got := postGitFixture(t, s, i == 1, other, "git/commit", commit); got != want {
				t.Fatalf("%s commit status=%d want %d", client, got, want)
			}
			if status := policyRequest(s, i == 1, "GET", other+"/git/status"); status.Code != 200 {
				t.Fatalf("%s status blocked: %d", client, status.Code)
			}
		}
		if got := postGitFixture(t, s, false, other, "checkpoints", map[string]string{"summary": "fixture"}); got != want {
			t.Fatalf("manual checkpoint status=%d want %d", got, want)
		}
	}
	check(true)
	if _, ok := s.cancelTask(taskActor{device: "owner"}, d, r.runID); !ok {
		t.Fatal("stop")
	}
	waitRunEnd(t, s, id)
	if r.outcome != "failed" || !r.writerBlocked {
		t.Fatal("no uncertain writer")
	}
	if release, err := s.reserveRestore(other, dir); err == nil {
		release()
		t.Fatal("checkpoint restore not blocked")
	}
	check(true)
	if contents, err := runGitCmd(t.Context(), dir, "show", ":main.txt"); err != nil || contents != "v1\n" {
		t.Fatalf("staged file was changed before release: %q %v", contents, err)
	}
	close(p.done)
	ctx, cancel := context.WithTimeout(t.Context(), 3*time.Second)
	defer cancel()
	release, ok := s.acquireWriter(ctx, newWriterFixture(dir))
	if !ok {
		t.Fatal("resume")
	}
	release()
	check(false)
}

func TestProjectGitOverlappingWorkspaces(t *testing.T) {
	s, _, rawA, rawB, _ := newPolicyFixture(t)
	a, b := canonicalDir(rawA), canonicalDir(rawB)
	parent := filepath.Dir(a)
	child := filepath.Join(a, "child")
	if err := os.Mkdir(child, 0700); err != nil {
		t.Fatal(err)
	}
	id := s.store.Create("codex", "writer", a, "").ID
	other := s.store.Create("codex", "other", b, "").ID
	// Already-active writers, including parent and child workspaces.
	for _, dir := range []string{parent, a, child} {
		unlock, ok := s.acquireWriter(t.Context(), newWriterFixture(dir))
		if !ok {
			t.Fatal("failed setup")
		}
		if release, err := s.reserveWorkspaceChange(id, a, false); err == nil {
			release()
			t.Fatalf("overlapping writer admitted: %s", dir)
		}
		unlock()
	}
	// Reverse order: manual changes block restore, other manual changes
	// and overlapping provider writes, but not an unrelated project.
	release, err := s.reserveWorkspaceChange(id, a, false)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.reserveRestore(id, a); err == nil {
		t.Fatal("restore overtook a Git mutation")
	}
	if _, err := s.reserveWorkspaceChange(id, a, false); err == nil {
		t.Fatal("two manual writers")
	}
	if code, _ := s.deleteIdleSession(id); code != 409 {
		t.Fatal("deleted while mutating", code)
	}
	bDone, err := s.reserveWorkspaceChange(other, b, false)
	if err != nil {
		t.Fatal(err)
	}
	bDone()
	ctx, cancel := context.WithTimeout(t.Context(), 75*time.Millisecond)
	defer cancel()
	if unlock, ok := s.acquireWriter(ctx, newWriterFixture(child)); ok {
		unlock()
		t.Fatal("provider overtook Git mutation")
	}
	release()
	restore, err := s.reserveRestore(id, rawA)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.reserveWorkspaceChange(id, a, false); err == nil {
		t.Fatal("Git write overtook restore")
	}
	restore()
	if err := s.setAccess(rawA, "chat"); err != nil {
		t.Fatal(err)
	}
	if _, err := s.reserveWorkspaceChange(id, a, false); err == nil {
		t.Fatal("lost control permission")
	}
}

func TestProjectGitCommitScope(t *testing.T) {
	ctx := t.Context()
	root := initTempGitRepo(t)
	dir := filepath.Join(root, "nested")
	if err := os.Mkdir(dir, 0700); err != nil {
		t.Fatal(err)
	}
	git := func(args ...string) string {
		t.Helper()
		out, err := runGitCmd(ctx, root, args...)
		if err != nil {
			t.Fatal(args, err)
		}
		return strings.TrimSpace(out)
	}
	write := func(name, content string) {
		t.Helper()
		if err := os.WriteFile(filepath.Join(root, name), []byte(content), 0600); err != nil {
			t.Fatal(err)
		}
	}
	write("nested/old", "move")
	write("nested/remove", "delete")
	write("nested/keep", "keep")
	git("add", "nested")
	git("commit", "-m", "init nested")
	write("main.txt", "outer staged")
	write("nested/keep", "inner staged")
	git("add", "main.txt", "nested/keep")
	write("main.txt", "outer unstaged")
	write("nested/keep", "inner unstaged")
	git("mv", "nested/old", "nested/new")
	git("rm", "nested/remove")
	if status := collectGitStatus(ctx, dir); len(status.Files) != 3 {
		t.Fatalf("unscoped status: %+v", status.Files)
	}
	if _, err := commitGitChanges(ctx, dir, "empty", nil, false); err == nil {
		t.Fatal("empty selection committed")
	}
	if _, err := commitGitChanges(ctx, dir, "selected", []string{"new", "remove"}, false); err != nil {
		t.Fatal(err)
	}
	if git("ls-tree", "-r", "--name-only", "HEAD", "nested") != "nested/keep\nnested/new" ||
		git("show", "HEAD:nested/keep") != "keep" || git("show", ":nested/keep") != "inner staged" {
		t.Fatal("rename, deletion or partially staged file changed unexpectedly")
	}
	if _, err := commitGitChanges(ctx, dir, "nested all", nil, true); err != nil {
		t.Fatal(err)
	}
	if git("show", "HEAD:main.txt") != "v1" || git("show", ":main.txt") != "outer staged" ||
		git("show", "HEAD:nested/keep") != "inner unstaged" {
		t.Fatal("commit crossed project boundary")
	}
}

func reviewedWorktreeStatus(t *testing.T, s *Server, id string) GitStatusResult {
	t.Helper()
	w := policyRequest(s, false, "GET", id+"/git/status")
	var st GitStatusResult
	if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &st) != nil || !st.IsGitRepo || len(st.Files) != 0 || st.WorktreeReview == "" {
		t.Fatalf("expected a reviewed clean worktree, got %d %s", w.Code, w.Body.String())
	}
	return st
}

func TestProjectGitWorktreeWriter(t *testing.T) {
	s, _, _, _, _ := newPolicyFixture(t)
	root := canonicalDir(initTempGitRepo(t))
	s.allowedDirs = []string{root}
	hold := func(path string) func() {
		unlock, ok := s.acquireWriter(t.Context(), newWriterFixture(path))
		if !ok {
			t.Fatal("writer setup")
		}
		return unlock
	}
	unlock := hold(root)
	if _, err := s.createWorkspaceTree(t.Context(), root, "topic"); err == nil {
		t.Fatal("created while writing")
	}
	unlock()
	wt, err := s.createWorkspaceTree(t.Context(), root, "topic")
	if err != nil {
		t.Fatal(err)
	}
	id := s.store.Create("codex", "worktree", wt.Path, "").ID
	review := reviewedWorktreeStatus(t, s, id).WorktreeReview
	d, _ := s.loadAnySession(id)
	target := promptTarget{d.ProviderID, wt.Path, d.OriginForm, d.ID, "control"}
	remove := func(want int) string {
		body, _ := json.Marshal(map[string]any{"workdir": root, "worktreePath": wt.Path,
			"sessionId": id, "expectedTarget": target, "worktreeReview": review})
		w := httptest.NewRecorder()
		s.handleLocalWorktrees(w, httptest.NewRequest("DELETE", "/local/git/worktrees", bytes.NewReader(body)))
		if w.Code != want {
			t.Fatalf("remove %d want %d: %s", w.Code, want, w.Body.String())
		}
		var result struct{ RecoveryPath string }
		if err := json.Unmarshal(w.Body.Bytes(), &result); err != nil {
			t.Fatal(err)
		}
		return result.RecoveryPath
	}
	unlock = hold(wt.Path)
	remove(409)
	unlock()
	original := target
	target.ProjectAccess = "chat"
	remove(409)
	target = original
	target.OriginForm += "-other"
	remove(409)
	target = original
	target.CanonicalSessionID += "-other"
	remove(409)
	target = original
	if _, err := removeGitWorktree(t.Context(), root, wt.Path, id, review, func() bool { return false }); err == nil || err.Error() != changedTarget {
		t.Fatal("ignored target change after status read")
	}
	recovery := remove(200)
	if _, err := os.Stat(wt.Path); !os.IsNotExist(err) {
		t.Fatal("clean worktree was not removed")
	}
	if pathKey(filepath.Dir(recovery)) != pathKey(filepath.Join(root, ".git")) {
		t.Fatalf("backup outside the repository's Git directory: %q", recovery)
	}
	saved := gitTxnFixture{t: t, dir: filepath.Join(recovery, "files")}
	saved.check("main.txt", "v1\n")
	if _, err := os.Lstat(filepath.Join(saved.dir, ".git")); !os.IsNotExist(err) {
		t.Fatal("retired files could attach to a future checkout")
	}
	for _, file := range []string{"git-link", "admin/index", "admin/HEAD"} {
		if st, err := os.Stat(filepath.Join(recovery, file)); err != nil || st.Size() == 0 {
			t.Fatalf("missing retired Git state %s: %v", file, err)
		}
	}
	if _, err := s.createWorkspaceTree(t.Context(), root, "topic"); err != nil {
		t.Fatalf("could not reuse retired branch: %v", err)
	}
	active := gitTxnFixture{t: t, dir: wt.Path}
	active.write("main.txt", "new checkout\n")
	saved.check("main.txt", "v1\n")
}

func TestProjectGitWorktreeCleanup(t *testing.T) {
	root := canonicalDir(initTempGitRepo(t))
	s, _, _, _, _ := newPolicyFixture(t)
	s.allowedDirs = []string{root}
	wt, err := s.createWorkspaceTree(t.Context(), root, "cleanup")
	if err != nil {
		t.Fatal(err)
	}
	id := s.store.Create("codex", "cleanup", wt.Path, "").ID
	review := reviewedWorktreeStatus(t, s, id).WorktreeReview
	d, _ := s.loadAnySession(id)
	target := promptTarget{d.ProviderID, wt.Path, d.OriginForm, d.ID, "control"}
	g := gitTxnFixture{t, wt.Path, s, false, id, &target}
	mainText := "v1\n"
	reject := func(force, legacy bool, want int) {
		t.Helper()
		payload := map[string]any{"workdir": root, "worktreePath": wt.Path, "force": force}
		if !legacy {
			payload["sessionId"], payload["expectedTarget"] = id, target
			payload["worktreeReview"] = review
		}
		body, _ := json.Marshal(payload)
		w := httptest.NewRecorder()
		s.handleLocalWorktrees(w, httptest.NewRequest("DELETE", "/local/git/worktrees", bytes.NewReader(body)))
		if w.Code != want {
			t.Fatalf("cleanup status %d want %d: %s", w.Code, want, w.Body.String())
		}
		g.check("main.txt", mainText)
	}
	// Missing or stale reviews must fail even while the checkout is clean.
	reject(true, true, 409)
	reject(false, true, 409)
	reject(true, false, 409)
	s.accessRules = map[string]string{pathKey(root): "chat"}
	reject(false, false, 403)
	s.accessRules = nil
	target.Workdir = root
	reject(false, false, 409)
	target.Workdir = wt.Path
	release, err := s.reserveRestore(id, wt.Path)
	if err != nil {
		t.Fatal(err)
	}
	reject(false, false, 409)
	release()
	g.git("worktree", "lock", wt.Path)
	reject(false, false, 409)
	g.git("worktree", "unlock", wt.Path)
	gitDir := g.git("rev-parse", "--absolute-git-dir")
	for _, name := range []string{"index.lock", "meshdesk-recovery-test/index"} {
		file := filepath.Join(gitDir, name)
		if err := os.MkdirAll(filepath.Dir(file), 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(file, []byte("saved"), 0600); err != nil {
			t.Fatal(err)
		}
		reject(false, false, 409)
		if b, err := os.ReadFile(file); err != nil || string(b) != "saved" {
			t.Fatal("lost recovery file")
		}
		if err := os.Remove(file); err != nil {
			t.Fatal(err)
		}
		if name != "index.lock" {
			if err := os.Remove(filepath.Dir(file)); err != nil {
				t.Fatal(err)
			}
		}
	}
	// Test ignored files separately before making any ordinary changes.
	g.write(".gitignore", "local.cache\n")
	g.git("add", ".gitignore")
	g.git("commit", "-m", "fixture ignore")
	review = reviewedWorktreeStatus(t, s, id).WorktreeReview
	g.write("local.cache", "local")
	reject(false, false, 409)
	g.check("local.cache", "local")
	if err := os.Remove(filepath.Join(wt.Path, "local.cache")); err != nil {
		t.Fatal(err)
	}
	mainText = "uncommitted\n"
	g.write("main.txt", mainText)
	reject(false, false, 409)
	for _, flag := range []string{"assume-unchanged", "skip-worktree"} {
		g.git("update-index", "--"+flag, "main.txt")
		if status := collectGitStatus(t.Context(), wt.Path); !status.IsGitRepo || len(status.Files) != 0 {
			t.Fatalf("%s should hide this edit in the normal file list", flag)
		}
		reject(false, false, 409)
		g.git("update-index", "--no-"+flag, "main.txt")
	}
	mainText = "v1\n"
	g.write("main.txt", mainText)
	g.write("note.txt", "new file")
	reject(false, false, 409)
	g.check("note.txt", "new file")
	g.git("add", "note.txt")
	reject(false, false, 409)
	if g.git("show", ":note.txt") != "new file" {
		t.Fatal("lost staged file")
	}
	g.write("note.txt", "local edits")
	g.write("new.txt", "new file")
	reject(true, true, 409)
	reject(false, false, 409)
	g.check("note.txt", "local edits")
	g.check("new.txt", "new file")
}

func TestProjectGitWorktreeLateSave(t *testing.T) {
	ctx := t.Context()
	root := canonicalDir(initTempGitRepo(t))
	main := gitTxnFixture{t: t, dir: root}
	main.write(".gitignore", "late.cache\n")
	main.git("add", ".gitignore")
	main.git("commit", "-m", "ignore test cache")
	wt, err := createGitWorktree(ctx, root, "saving")
	if err != nil {
		t.Fatal(err)
	}
	s, _, _, _, _ := newPolicyFixture(t)
	s.allowedDirs = []string{root}
	id := s.store.Create("codex", "saving", wt.Path, "").ID
	review := reviewedWorktreeStatus(t, s, id).WorktreeReview
	for _, name := range []string{"late.cache", "new.txt", "main.txt"} {
		t.Run(name, func(t *testing.T) {
			g := gitTxnFixture{t: t, dir: wt.Path}
			recovery, err := removeGitWorktree(ctx, root, wt.Path, id, review, func() bool {
				g.write(name, "late editor save")
				return true
			})
			if err == nil || recovery != "" || !strings.Contains(err.Error(), "未提交") {
				t.Fatalf("expected checkout restored after late save, got %q %v", recovery, err)
			}
			g.check(name, "late editor save")
			main.check("main.txt", "v1\n")
			if g.git("branch", "--show-current") != "saving" {
				t.Fatal("checkout registration lost")
			}
			if name != "main.txt" {
				if err := os.Remove(filepath.Join(wt.Path, name)); err != nil {
					t.Fatal(err)
				}
			}
		})
	}
}

func TestProjectGitWorktreeOtherRepository(t *testing.T) {
	root := canonicalDir(initTempGitRepo(t))
	other := canonicalDir(initTempGitRepo(t))
	tree := filepath.Join(root, ".meshdesk-worktrees", "unrelated")
	g := gitTxnFixture{t: t, dir: other}
	g.git("worktree", "add", "-b", "unrelated", tree)
	if _, err := removeGitWorktree(t.Context(), root, tree, "other", "", func() bool { return true }); err == nil || !strings.Contains(err.Error(), "仓库不匹配") {
		t.Fatal("retired another repository's checkout")
	}
	g.dir = tree
	g.check("main.txt", "v1\n")
}

func TestProjectGitConcurrentClients(t *testing.T) {
	for _, mode := range []string{"both-commit", "both-discard", "mixed", "mixed-reverse"} {
		t.Run(mode, func(t *testing.T) {
			repo := canonicalDir(initTempGitRepo(t))
			s, _, _, _, _ := newPolicyFixture(t)
			s.allowedDirs = []string{repo}
			gs := [2]*gitTxnFixture{}
			for i, n := range []string{"pc", "mobile"} {
				id := s.store.Create("codex", n, repo, "").ID
				d, _ := s.loadAnySession(id)
				gs[i] = &gitTxnFixture{t, repo, s, i == 1, id, &promptTarget{"codex", repo, d.OriginForm, id, "control"}}
			}
			g := gs[0]
			name := "main.txt"
			g.write(name, "desired")
			g.write("unrelated", "stage")
			g.git("add", "unrelated")
			g.write("unrelated", "work")
			before := g.state()
			version := gitTestVersion(t, repo, name)
			var code [2]int
			var commit [2]bool
			// Both clients reviewed the same snapshot. Parallel subtests start
			// together without deadlocking a runner configured with -parallel=1.
			t.Run("race", func(t *testing.T) {
				for i, n := range []string{"pc", "mobile"} {
					t.Run(n, func(t *testing.T) {
						t.Parallel()
						f := *gs[i]
						f.t = t
						commit[i] = mode == "both-commit" || mode == "mixed" && i == 0 || mode == "mixed-reverse" && i == 1
						if commit[i] {
							code[i] = f.commit(map[string]string{name: version}, name)
						} else {
							code[i] = f.discard(name, version, false)
						}
					})
				}
			})
			delta := g.git("rev-list", "--count", before[0]+"..HEAD")
			winner := 0
			if code[1] == 200 {
				winner = 1
			}
			if code[winner] != 200 || code[1-winner] != 409 {
				t.Fatal("expected one successful request and one conflict")
			}
			expect, nb := "v1", "0"
			if commit[winner] {
				expect = "desired"
				nb = "1"
			}
			if delta != nb || g.git("show", "HEAD:"+name) != expect || g.git("show", ":"+name) != expect {
				t.Error("winner did not match HEAD and index")
			}
			if commit[winner] {
				g.check(name, "desired")
			} else {
				g.check(name, "v1\n")
			}
			g.check("unrelated", "work")
			if g.git("show", ":unrelated") != "stage" {
				t.Error("lost other stage")
			}
			if _, err := os.Stat(filepath.Join(repo, ".git", "index.lock")); !os.IsNotExist(err) {
				t.Error("left a lock")
			}
		})
	}
}
