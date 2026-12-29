package server

import (
	"bytes"
	"encoding/json"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"testing"
)

func studioWorktreeGET(t *testing.T, s *Server, id string) func(string, int) json.RawMessage {
	return func(suffix string, want int) json.RawMessage {
		t.Helper()
		r := policyRequest(s, false, "GET", id+suffix)
		if r.Code != want || !json.Valid(r.Body.Bytes()) {
			t.Fatalf("session%s: got %d %s, want %d", suffix, r.Code, r.Body.String(), want)
		}
		return r.Body.Bytes()
	}
}

// The session still exists after cleanup, but refreshing its Git status
// returns 404. Capture both sides of the operation from the real handlers.
func TestStudioWorktreeReceipt(t *testing.T) {
	s, _, _, _, _ := newPolicyFixture(t)
	root := canonicalDir(initTempGitRepo(t))
	s.allowedDirs = []string{root}
	tree, err := s.createWorkspaceTree(t.Context(), root, "qa/worktree")
	if err != nil {
		t.Fatal(err)
	}
	id := s.store.Create("codex", "fixture", tree.Path, "").ID
	d, _ := s.loadAnySession(id)
	get := studioWorktreeGET(t, s, id)
	before, status := get("", 200), get("/git/status", 200)
	var st GitStatusResult
	if err := json.Unmarshal(status, &st); err != nil || st.WorktreeReview == "" {
		t.Fatalf("expected clean worktree: %s", status)
	}
	form, err := json.Marshal(map[string]any{
		"workdir": root, "worktreePath": tree.Path, "sessionId": id, "worktreeReview": st.WorktreeReview,
		"expectedTarget": promptTarget{d.ProviderID, tree.Path, d.OriginForm, d.ID, "control"},
	})
	if err != nil {
		t.Fatal(err)
	}
	w := httptest.NewRecorder()
	s.handleLocalWorktrees(w, httptest.NewRequest("DELETE", "/local/git/worktrees", bytes.NewReader(form)))
	var result struct{ RecoveryPath string }
	if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &result) != nil || result.RecoveryPath == "" {
		t.Fatalf("cleanup: %d %s", w.Code, w.Body.String())
	}
	backup := gitTxnFixture{t: t, dir: filepath.Join(result.RecoveryPath, "files")}
	backup.check("main.txt", "v1\n")
	after, missing := get("", 200), get("/git/status", 404)
	if err := s.setAccess(root, "chat"); err != nil {
		t.Fatal(err)
	}
	limited := get("", 200)
	if err := s.setAccess(root, "hidden"); err != nil {
		t.Fatal(err)
	}
	revoked := get("", 403)

	// Only the browser CI job installs Playwright. Keep its replay offline
	// and pass ephemeral paths over stdin rather than storing a fixture.
	if os.Getenv("MESHDESK_TEST_STUDIO_BROWSER") != "1" {
		return
	}
	replayStudioWorktree(t, "WorktreeReceipt", map[string]json.RawMessage{
		"before": before, "status": status, "form": form, "receipt": w.Body.Bytes(),
		"after": after, "missing": missing, "limited": limited, "revoked": revoked,
	})
}

// The browser can send the confirmed DELETE payload back on stdout.
func replayStudioWorktree(t *testing.T, suite string, fixture any) []byte {
	t.Helper()
	payload, err := json.Marshal(fixture)
	if err != nil {
		t.Fatal(err)
	}
	script := filepath.Join("..", "..", "..", "..", "scripts", "test_worktree_receipt.py")
	cmd := exec.CommandContext(t.Context(), "python", "-B", script, suite)
	cmd.Stdin = bytes.NewReader(payload)
	var diagnostics bytes.Buffer
	cmd.Stderr = &diagnostics
	out, err := cmd.Output()
	if err != nil {
		t.Fatalf("Studio %s replay: %v\n%s", suite, err, diagnostics.String())
	}
	return out
}

func TestStudioPendingWorktree(t *testing.T) {
	if os.Getenv("MESHDESK_TEST_STUDIO_BROWSER") != "1" {
		t.Skip("requires Playwright in browser CI")
	}
	s, _, _, _, _ := newPolicyFixture(t)
	root := canonicalDir(initTempGitRepo(t))
	s.allowedDirs = []string{root}
	main := gitTxnFixture{t: t, dir: root}
	main.git("commit", "--allow-empty", "-m", "middle")
	main.git("commit", "--allow-empty", "-m", "bad")
	tree, err := s.createWorkspaceTree(t.Context(), root, "qa/pending")
	if err != nil {
		t.Fatal(err)
	}
	g := gitTxnFixture{t: t, dir: tree.Path}
	id := s.store.Create("codex", "fixture", tree.Path, "").ID
	get := studioWorktreeGET(t, s, id)
	status := func() json.RawMessage { return get("/git/status", 200) }

	// Each snapshot has zero changed files, including the detached checkout.
	blocked := map[string]json.RawMessage{}
	main.git("commit", "--allow-empty", "-m", "upstream")
	g.git("merge", "--no-commit", "--no-ff", main.git("rev-parse", "HEAD"))
	blocked["merge"] = status()
	g.git("merge", "--abort")
	startNotesConflict(t, g)
	blocked["notes"] = status()
	g.git("notes", "--ref=a", "merge", "--abort")
	g.git("bisect", "start", "HEAD", "HEAD~2")
	if g.git("rev-parse", "--abbrev-ref", "HEAD") != "HEAD" {
		t.Fatal("expected a detached bisect step")
	}
	blocked["detached"] = status()
	g.git("bisect", "reset")
	startBisect := func() { g.git("bisect", "start", "--no-checkout", "HEAD", "HEAD~2") }
	startBisect()
	blocked["no-checkout"] = status()
	g.git("bisect", "reset")

	body := replayStudioWorktree(t, "PendingWorktree", map[string]any{
		"before": get("", 200), "status": status(), "blocked": blocked,
	})
	// Another client starts bisect after confirmation, before the request
	// reaches the handler. The checkout, HEAD and branch have not changed.
	startBisect()
	log := g.git("bisect", "log")
	w := httptest.NewRecorder()
	s.handleLocalWorktrees(w, httptest.NewRequest("DELETE", "/local/git/worktrees", bytes.NewReader(body)))
	var expected GitStatusResult
	var result struct{ Error, RecoveryPath string }
	if json.Unmarshal(blocked["no-checkout"], &expected) != nil || expected.WorktreeBlockReason == "" ||
		w.Code != 409 || json.Unmarshal(w.Body.Bytes(), &result) != nil ||
		result.Error != expected.WorktreeBlockReason || result.RecoveryPath != "" {
		t.Fatalf("expected pending bisect rejection: %d %s", w.Code, w.Body.String())
	}
	g.check("main.txt", "v1\n")
	if log == "" || g.git("bisect", "log") != log {
		t.Fatal("rejected browser request changed the running bisect")
	}
	g.git("bisect", "reset")
}
