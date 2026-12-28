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
	get := func(suffix string, want int) json.RawMessage {
		t.Helper()
		r := policyRequest(s, false, "GET", id+suffix)
		if r.Code != want || !json.Valid(r.Body.Bytes()) {
			t.Fatalf("session%s: got %d %s, want %d", suffix, r.Code, r.Body.String(), want)
		}
		return r.Body.Bytes()
	}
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
	payload, err := json.Marshal(map[string]json.RawMessage{
		"before": before, "status": status, "form": form, "receipt": w.Body.Bytes(),
		"after": after, "missing": missing, "limited": limited, "revoked": revoked,
	})
	if err != nil {
		t.Fatal(err)
	}
	script := filepath.Join("..", "..", "..", "..", "scripts", "test_worktree_receipt.py")
	cmd := exec.CommandContext(t.Context(), "python", "-B", script)
	cmd.Stdin = bytes.NewReader(payload)
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("Studio receipt replay: %v\n%s", err, out)
	}
}
