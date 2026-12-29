package server

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
)

// A clean file list can also mean the user resolved every conflict with
// "ours", but has not continued or aborted the operation yet.
func TestProjectGitWorktreeOperation(t *testing.T) {
	for _, tc := range []struct {
		name, marker string
		args         []string
	}{
		{"resolved", "MERGE_HEAD", []string{"merge", "--no-ff", "--no-commit"}},
		{"dirty", "MERGE_HEAD", []string{"merge", "--no-ff", "--no-commit"}},
		{"empty", "MERGE_HEAD", []string{"merge", "--no-ff", "--no-commit"}},
		{"late", "MERGE_HEAD", []string{"merge", "--no-ff", "--no-commit"}},
		{"pick", "CHERRY_PICK_HEAD", []string{"cherry-pick"}},
		{"revert", "REVERT_HEAD", []string{"revert"}},
		{"mergeBackend", "rebase-merge", []string{"rebase", "--merge"}},
		{"applyBackend", "rebase-apply", []string{"rebase", "--apply"}},
		{"sequence", "sequencer", []string{"cherry-pick"}},
	} {
		root := canonicalDir(initTempGitRepo(t))
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			s, _, _, _, _ := newPolicyFixture(t)
			s.allowedDirs = []string{root}
			main := gitTxnFixture{t: t, dir: root}
			start := main.git("rev-parse", "HEAD")
			empty := tc.name == "empty" || tc.name == "late"
			conflict := !empty && tc.name != "dirty"
			if !empty {
				main.write("main.txt", "upstream\n")
			}
			main.git("commit", "--allow-empty", "-am", "upstream")
			ref := main.git("rev-parse", "HEAD")
			args := append(tc.args, ref)
			if tc.name == "revert" {
				start = ref
			}
			if tc.name == "sequence" {
				main.git("commit", "--allow-empty", "-m", "next")
				args = append(args, main.git("rev-parse", "HEAD"))
			}
			main.git("branch", "topic", start)
			wt, err := s.createWorkspaceTree(t.Context(), root, "topic")
			if err != nil {
				t.Fatal(err)
			}
			g := gitTxnFixture{t: t, dir: wt.Path}
			if conflict {
				g.write("main.txt", "local\n")
				g.git("commit", "-am", "local")
			}
			id := s.store.Create("codex", "fixture", wt.Path, "").ID
			d, _ := s.loadAnySession(id)
			target := promptTarget{d.ProviderID, wt.Path, d.OriginForm, d.ID, "control"}
			remove := func(review string, want int) string {
				t.Helper()
				raw, err := json.Marshal(map[string]any{"workdir": root, "worktreePath": wt.Path,
					"sessionId": id, "expectedTarget": target, "worktreeReview": review})
				if err != nil {
					t.Fatal(err)
				}
				w := httptest.NewRecorder()
				s.handleLocalWorktrees(w, httptest.NewRequest("DELETE", "/local/git/worktrees", bytes.NewReader(raw)))
				var result struct{ RecoveryPath, Error string }
				if w.Code != want || json.Unmarshal(w.Body.Bytes(), &result) != nil ||
					(want == 200) != (result.RecoveryPath != "") || want == 409 && result.Error != errGitInProgress.Error() {
					t.Fatalf("cleanup got %d %s, want %d", w.Code, w.Body.String(), want)
				}
				return result.RecoveryPath
			}
			admin := g.git("rev-parse", "--absolute-git-dir")
			marker := filepath.Join(admin, tc.marker)
			old := reviewedWorktreeStatus(t, s, id).WorktreeReview
			if tc.name == "late" {
				saved, err := removeGitWorktree(t.Context(), root, wt.Path, id, old, func() bool {
					g.git(args...)
					return true
				})
				if saved != "" || !errors.Is(err, errGitInProgress) {
					t.Fatalf("late merge changed checkout: %q %v", saved, err)
				}
			} else if conflict {
				if _, err := runGitCmd(t.Context(), wt.Path, args...); err == nil || g.git("ls-files", "--unmerged") == "" {
					t.Fatalf("expected conflict, got %v", err)
				}
				g.git("checkout", "--ours", "--", "main.txt")
				g.git("add", "main.txt")
			} else {
				g.git(args...)
			}
			before := g.state()
			if _, err := os.Lstat(marker); err != nil || (before[2] == "") != (tc.name != "dirty") {
				t.Fatalf("missing pending operation: %v %q", err, before)
			}
			w := policyRequest(s, false, "GET", id+"/git/status")
			var st GitStatusResult
			if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &st) != nil || !st.IsGitRepo ||
				st.WorktreeReview != "" || st.WorktreeBlockReason != errGitInProgress.Error() {
				t.Fatalf("offered cleanup while %s exists: %s", tc.marker, w.Body.String())
			}
			remove(old, 409)
			if _, err := os.Lstat(marker); err != nil || g.state() != before {
				t.Fatal("changed pending operation")
			}
			g.git(tc.args[0], "--abort")
			if _, err := os.Lstat(marker); !os.IsNotExist(err) {
				t.Fatal("operation still active after abort")
			}
			// Operations in other checkouts must not block this one.
			main.write(".git/MERGE_HEAD", ref+"\n")
			fresh := reviewedWorktreeStatus(t, s, id)
			saved := remove(fresh.WorktreeReview, 200)
			main.check(".git/MERGE_HEAD", ref+"\n")
			for _, name := range []string{"locked", "index.lock"} {
				if _, err := os.Lstat(filepath.Join(saved, "admin", name)); !os.IsNotExist(err) {
					t.Fatalf("retired lock %s: %v", name, err)
				}
			}
			backup := gitTxnFixture{t: t, dir: filepath.Join(saved, "files")}
			if conflict {
				backup.check("main.txt", "local\n")
			} else {
				backup.check("main.txt", "v1\n")
			}
		})
	}
}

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
