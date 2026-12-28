package server

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
)

func TestProjectGitWorktreeReview(t *testing.T) {
	ctx := t.Context()
	s, _, _, _, _ := newPolicyFixture(t)
	root := canonicalDir(initTempGitRepo(t))
	s.allowedDirs = []string{root}
	main := gitTxnFixture{t: t, dir: root}
	create := func(branch string) string {
		t.Helper()
		wt, err := s.createWorkspaceTree(ctx, root, branch)
		if err != nil {
			t.Fatal(err)
		}
		return wt.Path
	}
	tree := create("review/topic")
	g := gitTxnFixture{t: t, dir: tree}
	first := s.store.Create("codex", "first", tree, "").ID
	second := s.store.Create("codex", "second", tree, "").ID
	request := func(id, review string) []byte {
		t.Helper()
		d, _ := s.loadAnySession(id)
		payload := map[string]any{
			"workdir": root, "worktreePath": tree, "sessionId": id,
			"expectedTarget": promptTarget{d.ProviderID, tree, d.OriginForm, d.ID, "control"},
		}
		if review != "" {
			payload["worktreeReview"] = review
		}
		raw, err := json.Marshal(payload)
		if err != nil {
			t.Fatal(err)
		}
		return raw
	}
	send := func(raw []byte) *httptest.ResponseRecorder {
		w := httptest.NewRecorder()
		s.handleLocalWorktrees(w, httptest.NewRequest("DELETE", "/local/git/worktrees", bytes.NewReader(raw)))
		return w
	}
	verify := func(w *httptest.ResponseRecorder, code int) string {
		t.Helper()
		var result struct{ RecoveryPath string }
		if w.Code != code || json.Unmarshal(w.Body.Bytes(), &result) != nil || (code == 200) != (result.RecoveryPath != "") {
			t.Fatalf("cleanup got %d %s, want %d", w.Code, w.Body.String(), code)
		}
		return result.RecoveryPath
	}
	review := func(id string) string {
		t.Helper()
		return reviewedWorktreeStatus(t, s, id).WorktreeReview
	}

	// A session-only request from the previous release, and another
	// session's review of exactly this path, cannot authorize cleanup.
	initial := review(first)
	old := request(first, initial)
	verify(send(request(first, "")), 409)
	verify(send(request(second, initial)), 409)
	g.check("main.txt", "v1\n")

	// A second view has retired the original checkout. Even its branch,
	// common repository, path and HEAD can all be identical on recreation.
	saved := verify(send(request(second, review(second))), 200)
	backup := gitTxnFixture{t: t, dir: filepath.Join(saved, "files")}
	if create("review/topic") != tree || review(first) == initial {
		t.Fatal("same-name checkout did not get a new identity")
	}
	verify(send(old), 409)
	g.check("main.txt", "v1\n")
	backup.check("main.txt", "v1\n")

	// A different branch can normalize to the same directory. Preserve the
	// replacement both while it has uncommitted files and after it is clean.
	stale := request(first, review(first))
	verify(send(request(second, review(second))), 200)
	if create("review-topic") != tree {
		t.Fatal("expected reused path")
	}
	g.write("main.txt", "next workspace\n")
	verify(send(stale), 409)
	g.check("main.txt", "next workspace\n")
	g.git("add", "main.txt")
	g.git("commit", "-m", "new checkout")
	verify(send(stale), 409)
	g.check("main.txt", "next workspace\n")

	// Switching branches at the same revision and advancing only HEAD
	// are independent invalidation events, even with identical files.
	beforeSwitch := request(first, review(first))
	g.git("switch", "-c", "second-branch")
	verify(send(beforeSwitch), 409)
	beforeCommit := request(first, review(first))
	g.git("commit", "--allow-empty", "-m", "advance HEAD")
	verify(send(beforeCommit), 409)
	g.check("main.txt", "next workspace\n")

	// Two fresh confirmations for the same checkout can retire it only once.
	a, b := request(first, review(first)), request(second, review(second))
	responses := make(chan *httptest.ResponseRecorder, 2)
	start := make(chan struct{})
	for _, raw := range [][]byte{a, b} {
		go func() { <-start; responses <- send(raw) }()
	}
	close(start)
	x, y := <-responses, <-responses
	if y.Code == 200 {
		x, y = y, x
	}
	retired := verify(x, 200)
	verify(y, 409)
	last := gitTxnFixture{t: t, dir: filepath.Join(retired, "files")}
	last.check("main.txt", "next workspace\n")
	backup.check("main.txt", "v1\n")
	main.check("main.txt", "v1\n")
	if _, err := os.Lstat(tree); !os.IsNotExist(err) {
		t.Fatal("checkout still active")
	}
}

func TestProjectGitWorktreeReviewDuringCleanup(t *testing.T) {
	s, _, _, _, _ := newPolicyFixture(t)
	root := canonicalDir(initTempGitRepo(t))
	s.allowedDirs = []string{root}
	wt, err := s.createWorkspaceTree(t.Context(), root, "review-late")
	if err != nil {
		t.Fatal(err)
	}
	id := s.store.Create("codex", "late", wt.Path, "").ID
	for _, mode := range []string{"cancel", "indexBusy", "switchBranch", "advanceHead"} {
		t.Run(mode, func(t *testing.T) {
			g := gitTxnFixture{t: t, dir: wt.Path}
			admin := g.git("rev-parse", "--absolute-git-dir")
			index := filepath.Join(admin, "index.lock")
			ctx, cancel := context.WithCancel(t.Context())
			defer cancel()
			review := reviewedWorktreeStatus(t, s, id).WorktreeReview
			called := false
			saved, err := removeGitWorktree(ctx, root, wt.Path, id, review, func() bool {
				called = true
				switch mode {
				case "cancel":
					cancel()
				case "indexBusy":
					if err := os.WriteFile(index, []byte("in progress"), 0600); err != nil {
						t.Fatal(err)
					}
				case "switchBranch":
					g.git("switch", "-c", "switched")
				case "advanceHead":
					g.git("commit", "--allow-empty", "-m", "late advancement")
				}
				return true
			})
			if !called || err == nil || saved != "" {
				t.Fatalf("late change did not stop cleanup: %v %q %v", called, saved, err)
			}
			if mode == "indexBusy" {
				if data, err := os.ReadFile(index); err != nil || string(data) != "in progress" {
					t.Fatal("lost index lock")
				}
				if err := os.Remove(index); err != nil {
					t.Fatal(err)
				}
			}
			g.check("main.txt", "v1\n")
			if _, err := os.Stat(filepath.Join(admin, "locked")); !os.IsNotExist(err) {
				t.Fatal("lock leaked")
			}
			if g.git("rev-parse", "--absolute-git-dir") != admin {
				t.Fatal("worktree registration changed")
			}
		})
	}
}
