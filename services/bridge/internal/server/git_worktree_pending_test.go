package server

import (
	"bytes"
	"encoding/json"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
)

// Cleanup must preserve a manual edit even if Git already removed its refs.
// An empty notes directory after a completed merge is harmless.
func TestProjectGitWorktreePendingMetadata(t *testing.T) {
	admin := t.TempDir()
	notes := filepath.Join(admin, "NOTES_MERGE_WORKTREE")
	if err := os.Mkdir(notes, 0700); err != nil {
		t.Fatal(err)
	}
	if err := checkWorktreeOperation(admin); err != nil {
		t.Fatalf("empty notes directory blocked cleanup: %v", err)
	}
	for _, tc := range []struct {
		marker string
		want   error
	}{
		{"BISECT_START", errWorktreeBisect},
		{"NOTES_MERGE_PARTIAL", errWorktreeNotes},
		{"NOTES_MERGE_REF", errWorktreeNotes},
		{"NOTES_MERGE_WORKTREE/resolution", errWorktreeNotes},
	} {
		path := filepath.Join(admin, tc.marker)
		if err := os.WriteFile(path, []byte("pending"), 0600); err != nil {
			t.Fatal(err)
		}
		if err := checkWorktreeOperation(admin); err != tc.want {
			t.Fatalf("%s: got %v, want %v", tc.marker, err, tc.want)
		}
		if err := checkGitOperation(admin); err != nil {
			t.Fatalf("%s interfered with normal commits: %v", tc.marker, err)
		}
		if err := os.Remove(path); err != nil {
			t.Fatal(err)
		}
	}
}

// Stop after editing a real notes merge conflict. The user's resolution
// lives in the private Git directory, outside the usual worktree file list.
func startNotesConflict(t *testing.T, g gitTxnFixture) string {
	t.Helper()
	g.git("notes", "--ref=a", "add", "-m", "original", "HEAD")
	g.git("update-ref", "refs/notes/b", g.git("rev-parse", "refs/notes/a"))
	g.git("notes", "--ref=a", "add", "-f", "-m", "first", "HEAD")
	g.git("notes", "--ref=b", "add", "-f", "-m", "second", "HEAD")
	if _, err := runGitCmd(t.Context(), g.dir, "notes", "--ref=a", "merge", "b"); err == nil {
		t.Fatal("expected notes merge conflict")
	}
	path := filepath.Join(g.git("rev-parse", "--absolute-git-dir"), "NOTES_MERGE_WORKTREE", g.git("rev-parse", "HEAD"))
	if _, err := os.Stat(path); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte("manual resolution\n"), 0600); err != nil {
		t.Fatal(err)
	}
	return path
}

func TestProjectGitWorktreePending(t *testing.T) {
	for _, mode := range []string{"bisect", "noCheckout", "detached", "notesCommit", "notesAbort"} {
		root := canonicalDir(initTempGitRepo(t))
		t.Run(mode, func(t *testing.T) {
			t.Parallel()
			s, _, _, _, _ := newPolicyFixture(t)
			s.allowedDirs = []string{root}
			main := gitTxnFixture{t: t, dir: root}
			if mode == "detached" || mode == "noCheckout" {
				main.git("commit", "--allow-empty", "-m", "middle")
				main.git("commit", "--allow-empty", "-m", "bad")
			}
			wt, err := s.createWorkspaceTree(t.Context(), root, "topic")
			if err != nil {
				t.Fatal(err)
			}
			g := gitTxnFixture{t: t, dir: wt.Path}
			id := s.store.Create("codex", "fixture", wt.Path, "").ID
			d, _ := s.loadAnySession(id)
			remove := func(review string, want int, reason string) string {
				t.Helper()
				raw, err := json.Marshal(map[string]any{
					"workdir": root, "worktreePath": wt.Path, "sessionId": id, "worktreeReview": review,
					"expectedTarget": promptTarget{d.ProviderID, wt.Path, d.OriginForm, d.ID, "control"},
				})
				if err != nil {
					t.Fatal(err)
				}
				w := httptest.NewRecorder()
				s.handleLocalWorktrees(w, httptest.NewRequest("DELETE", "/local/git/worktrees", bytes.NewReader(raw)))
				var result struct{ RecoveryPath, Error string }
				if w.Code != want || json.Unmarshal(w.Body.Bytes(), &result) != nil ||
					(want == 200) != (result.RecoveryPath != "") || result.Error != reason {
					t.Fatalf("cleanup got %d %s, want %d %q", w.Code, w.Body.String(), want, reason)
				}
				return result.RecoveryPath
			}
			old := reviewedWorktreeStatus(t, s, id).WorktreeReview
			var note string
			switch mode {
			case "bisect":
				g.git("bisect", "start")
			case "detached":
				g.git("bisect", "start", "HEAD", "HEAD~2")
				if g.git("rev-parse", "--abbrev-ref", "HEAD") != "HEAD" {
					t.Fatal("bisect did not detach HEAD")
				}
			case "notesAbort":
				note = startNotesConflict(t, g)
			case "notesCommit", "noCheckout":
				// Start an operation after the first clean check, without
				// changing the reviewed branch, commit or file list.
				started := false
				saved, err := removeGitWorktree(t.Context(), root, wt.Path, id, old, func() bool {
					started = true
					if mode == "notesCommit" {
						note = startNotesConflict(t, g)
					} else {
						g.git("bisect", "start", "--no-checkout", "HEAD", "HEAD~2")
					}
					return true
				})
				if !started || saved != "" || err == nil {
					t.Fatalf("late operation: started=%t backup=%q err=%v", started, saved, err)
				}
			}
			before := g.state()
			w := policyRequest(s, false, "GET", id+"/git/status")
			var st GitStatusResult
			if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &st) != nil || !st.IsGitRepo ||
				before[2] != "" || len(st.Files) != 0 || st.WorktreeReview != "" || st.WorktreeBlockReason == "" {
				t.Fatalf("expected a blocked clean checkout, got %d %s", w.Code, w.Body.String())
			}
			remove(old, 409, st.WorktreeBlockReason)
			if g.state() != before {
				t.Fatal("pending checkout changed")
			}
			g.check("main.txt", "v1\n")
			if note != "" {
				if content, err := os.ReadFile(note); err != nil || string(content) != "manual resolution\n" {
					t.Fatalf("notes resolution changed: %q %v", content, err)
				}
				if mode == "notesCommit" {
					g.git("notes", "--ref=a", "merge", "--commit")
					if g.git("notes", "--ref=a", "show", "HEAD") != "manual resolution" {
						t.Fatal("could not finish the original resolution")
					}
				} else {
					g.git("notes", "--ref=a", "merge", "--abort")
				}
			} else {
				if g.git("bisect", "log") == "" {
					t.Fatal("bisect state lost")
				}
				g.git("bisect", "reset")
			}

			// Pending work in a different checkout must remain independent.
			main.git("bisect", "start")
			log := main.git("bisect", "log")
			fresh := reviewedWorktreeStatus(t, s, id)
			saved := remove(fresh.WorktreeReview, 200, "")
			backup := gitTxnFixture{t: t, dir: filepath.Join(saved, "files")}
			backup.check("main.txt", "v1\n")
			if log == "" || main.git("bisect", "log") != log {
				t.Fatal("cleanup disturbed another checkout's bisect")
			}
			main.git("bisect", "reset")
		})
	}
}
