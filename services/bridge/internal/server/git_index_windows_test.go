package server

import (
	"os"
	"path/filepath"
	"testing"
	"time"
)

// A reader can block replacement even when there is no competing index.lock.
// Verify all three versions through the actual desktop and encrypted routes.
func TestProjectGitIndexPublicationWindows(t *testing.T) {
	runGitTxnClients(t, func(t *testing.T, g *gitTxnFixture) {
		index := filepath.Join(g.dir, ".git", "index")
		for _, operation := range []string{"discard", "commit"} {
			name := operation + ".txt"
			g.write(name, "base")
			g.git("add", name)
			g.git("commit", "--only", "-m", "fixture", "--", name)
			g.write(name, "staged")
			g.git("add", name)
			g.write(name, "working")
			version := gitTestVersion(t, g.dir, name)
			write := func() int {
				if operation == "commit" {
					return g.commit(map[string]string{name: version}, name)
				}
				return g.discard(name, version, false)
			}
			before := g.state()
			reader, err := os.Open(index)
			if err != nil {
				t.Fatal(err)
			}
			code := write()
			reader.Close()
			if code != 409 || before != g.state() || g.git("show", ":"+name) != "staged" {
				t.Fatalf("%s split while index in use: HTTP %d, before %q after %q", operation, code, before, g.state())
			}
			g.check(name, "working")
			if _, err := os.Stat(index + ".lock"); !os.IsNotExist(err) {
				t.Fatalf("writer lock left after %s: %v", operation, err)
			}

			// Release the reader and explicitly confirm the same snapshot again.
			if code := write(); code != 200 {
				t.Fatalf("%s after close: HTTP %d", operation, code)
			}
			want := "base"
			if operation == "commit" {
				want = "working"
			}
			if g.git("show", "HEAD:"+name) != want || g.git("show", ":"+name) != want || g.state()[2] != "" {
				t.Fatalf("%s after close left inconsistent state: %q", operation, g.state())
			}
			g.check(name, want)
		}
	})
}

func TestProjectGitIndexPublicationTransientReader(t *testing.T) {
	index := filepath.Join(t.TempDir(), "index")
	tx := &gitIndexTxn{index: index, lock: index + ".lock"}
	for path, content := range map[string]string{index: "old", tx.lock: "prepared"} {
		if err := os.WriteFile(path, []byte(content), 0600); err != nil {
			t.Fatal(err)
		}
	}
	if err := tx.reserve(); err != nil {
		t.Fatal(err)
	}
	defer tx.unreserve()
	if f, err := os.Open(index); err == nil {
		f.Close()
		t.Fatal("a conflicting reader entered during publication")
	}
	tx.unreserve()
	reader, err := os.Open(index)
	if err != nil {
		t.Fatal(err)
	}
	// Simulate a reader that arrives in the final close-to-rename interval.
	done := make(chan struct{})
	time.AfterFunc(20*time.Millisecond, func() {
		reader.Close()
		close(done)
	})
	err = tx.publish()
	<-done
	if got, readErr := os.ReadFile(index); err != nil || readErr != nil || string(got) != "prepared" || tx.lock != "" {
		t.Fatalf("transient reader: %q, %v %v", got, err, readErr)
	}
}
