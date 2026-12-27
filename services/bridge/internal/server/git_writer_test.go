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
	remove := func(want int) {
		body, _ := json.Marshal(map[string]string{"workdir": root, "worktreePath": wt.Path})
		w := httptest.NewRecorder()
		s.handleLocalWorktrees(w, httptest.NewRequest("DELETE", "/local/git/worktrees", bytes.NewReader(body)))
		if w.Code != want {
			t.Fatalf("remove %d want %d: %s", w.Code, want, w.Body.String())
		}
	}
	unlock = hold(wt.Path)
	remove(409)
	unlock()
	remove(200)
}
