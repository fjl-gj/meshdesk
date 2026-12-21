package discovery

import (
	"database/sql"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestCodexCompressedStateHints(t *testing.T) {
	home := t.TempDir()
	db, err := sql.Open("sqlite", filepath.Join(home, "state_5.sqlite"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if _, err = db.Exec(`CREATE TABLE threads (id TEXT, rollout_path TEXT, archived INTEGER, thread_source TEXT, updated_at INTEGER, title TEXT)`); err != nil {
		t.Fatal(err)
	}
	dir := filepath.Join(home, "sessions")
	for _, row := range []struct {
		id, source string
		archived   int
	}{
		{"demo", "user", 0}, {"bot", "subagent", 0}, {"review", "guardian_review", 0}, {"archived", "user", 1},
	} {
		path := filepath.Join(dir, "rollout-"+row.id+".jsonl")
		if _, err = db.Exec("INSERT INTO threads VALUES (?,?,?,?,?,?)", row.id, path, row.archived, row.source, 1700000000, "Indexed title"); err != nil {
			t.Fatal(err)
		}
		writeConcatZstd(t, path+".zst", []string{
			`{"type":"session_meta","payload":{"id":"` + row.id + `","cwd":"/repo/old","source":"exec"}}`,
			`{"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"text":"saved"}]}}`,
		})
	}
	idx := NewCodexIndex(dir)
	list := idx.List(0)
	if len(list) != 1 || list[0].ID != "cdx_demo" || list[0].Title != "Indexed title" || list[0].UpdatedAt.Unix() != 1700000000 {
		t.Fatalf("incorrect index hints: %+v", list)
	}
	det, err := idx.Load("demo")
	if err != nil || det.Title != list[0].Title || !det.UpdatedAt.Equal(list[0].UpdatedAt) || len(det.Messages) != 1 {
		t.Fatalf("inconsistent detail: %v", err)
	}
}

func TestCodexLargeCompressedHistory(t *testing.T) {
	path := filepath.Join(t.TempDir(), "large.jsonl.zst")
	writeConcatZstd(t, path, []string{
		`{"type":"session_meta","payload":{"id":"large","cwd":"/repo/old","source":"cli"}}`,
		`{"type":"turn_context","payload":{"model":"test-model"}}`,
		`{"type":"event_msg","payload":{"type":"user_message","message":"Initial task"}}`,
		strings.Repeat("x", 2*codexTailBytes),
		`{"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"text":"last answer"}]}}`,
	})
	_, title, _, msgs := parseCodexSession(path)
	if title != "Initial task" || len(msgs) != 1 || msgs[0].Content != "last answer" {
		t.Fatalf("lost tail: %q, %d messages", title, len(msgs))
	}
}

func TestCodexCompressedSessionLifecycle(t *testing.T) {
	home := t.TempDir()
	dir := filepath.Join(home, "sessions")
	path := filepath.Join(dir, "2026", "10", "05", "rollout-demo.jsonl")
	frames := []string{
		`{"type":"session_meta","payload":{"id":"demo","cwd":"/repo/old","source":"vscode"}}`,
		`{"type":"turn_context","payload":{"model":"test-model"}}`,
		`{"type":"response_item","payload":{"type":"message","role":"user","content":[{"text":"older task"}]}}`,
		`{"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"text":"older answer"}]}}`,
	}
	writeConcatZstd(t, path+".zst", frames)
	writeConcatZstd(t, filepath.Join(dir, "internal.jsonl.zst"), []string{
		`{"type":"session_meta","payload":{"id":"child","source":{"subagent":{"thread_spawn":{}}}}}`, frames[2],
	})
	if err := os.WriteFile(filepath.Join(home, "session_index.jsonl"), []byte(`{"id":"demo","thread_name":"Renamed"}`), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "bad.jsonl.zst"), []byte("broken"), 0600); err != nil {
		t.Fatal(err)
	}
	idx := NewCodexIndex(dir)
	list := idx.List(0)
	if len(list) != 1 || list[0].ID != "cdx_demo" || list[0].ProjectName != "old" || list[0].Title != "Renamed" || list[0].Model != "test-model" || list[0].OriginForm != "desktop" || list[0].Running {
		t.Fatalf("unexpected compressed sessions: %+v", list)
	}
	det, err := idx.Load("demo")
	if err != nil || len(det.Messages) != 2 || det.Messages[1].Content != "older answer" {
		t.Fatalf("missing compressed history: %v", err)
	}

	// A resumed rollout can briefly coexist with the compressed file.
	if err := os.WriteFile(path, []byte(strings.Join(frames[:3], "\n")), 0600); err != nil {
		t.Fatal(err)
	}
	future := time.Now().Add(time.Second)
	if err := os.Chtimes(path+".zst", future, future); err != nil {
		t.Fatal(err)
	}
	if list = idx.List(0); len(list) != 1 {
		t.Fatalf("duplicate thread: %d", len(list))
	}
	det, err = idx.Load("demo")
	if err != nil || len(det.Messages) != 1 {
		t.Fatalf("expected live rollout: %v", err)
	}
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	det, err = idx.Load("demo")
	if err != nil || len(det.Messages) != 2 {
		t.Fatalf("cannot reopen after compression: %v", err)
	}
}

func TestCodexSkipsInternalFilesBeforeApplyingLimit(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "older.jsonl")
	raw := `{"type":"session_meta","payload":{"id":"first","source":"cli"}}
{"type":"event_msg","payload":{"type":"user_message","message":"Find me"}}`
	if err := os.WriteFile(path, []byte(raw), 0600); err != nil {
		t.Fatal(err)
	}
	past := time.Now().Add(-time.Hour)
	if err := os.Chtimes(path, past, past); err != nil {
		t.Fatal(err)
	}
	for i := 0; i < 12; i++ {
		name := filepath.Join(dir, string(rune('a'+i))+".jsonl")
		if err := os.WriteFile(name, []byte(`{"type":"session_meta","payload":{"id":"bot","source":{"subagent":{}}}}`), 0600); err != nil {
			t.Fatal(err)
		}
	}
	if list := NewCodexIndex(dir).List(1); len(list) != 1 || list[0].ID != "cdx_first" {
		t.Fatal("user session masked by subagents")
	}
}
