package store

import (
	"encoding/json"
	"path/filepath"
	"strings"
	"testing"
)

func TestSessionStoreTurnReceiptsPersistAndPreserveOldRows(t *testing.T) {
	path := filepath.Join(t.TempDir(), "sessions.json")
	st, err := NewSessionStore(path)
	if err != nil {
		t.Fatal(err)
	}
	id := st.Create("codex", "legacy session", "/demo", "").ID
	other := st.Create("codex", "other", "/demo", "").ID
	if err := st.AppendAssistantMessage(id, "old", "", "", nil); err != nil {
		t.Fatal(err)
	}
	prompt := Message{Role: "user", RunID: "run_a", Content: "question"}
	reply := Message{Role: "assistant", RunID: "run_a", Outcome: "succeeded", Content: "answer",
		ToolSteps: []ToolStep{{ToolName: "command", Summary: "go test"}}}
	if err := st.AppendTurnMessage(id, "", prompt); err != nil {
		t.Fatal(err)
	}
	if err := st.AppendTurnMessage(other, "", reply); err == nil {
		t.Fatal("orphan reply in another session")
	}
	if err := st.AppendTurnMessage(id, "thread", reply); err != nil {
		t.Fatal(err)
	}
	reply.ToolSteps[0].Summary = "modified"
	for _, invalid := range []Message{prompt, reply,
		{Role: "user", Content: "no run"}, {Role: "user", RunID: "b", Outcome: "succeeded"},
		{Role: "user", RunID: " b"}, {Role: "assistant", RunID: "b", Outcome: "published"},
	} {
		if err := st.AppendTurnMessage(id, "", invalid); err == nil {
			t.Fatal("accepted invalid or duplicate receipt", invalid)
		}
	}
	reloaded, err := NewSessionStore(path)
	if err != nil {
		t.Fatal(err)
	}
	got, ok := reloaded.Get(id)
	if !ok || len(got.Messages) != 3 || got.RemoteSessionID != "thread" {
		t.Fatalf("bad persisted session %+v", got)
	}
	old, err := json.Marshal(got.Messages[0])
	if err != nil || strings.Contains(string(old), "runId") || strings.Contains(string(old), "outcome") {
		t.Fatalf("legacy receipt was invented: %s", old)
	}
	q, a := got.Messages[1], got.Messages[2]
	if q.RunID != prompt.RunID || q.Outcome != "" || a.RunID != q.RunID || a.Outcome != reply.Outcome ||
		len(a.ToolSteps) != 1 || a.ToolSteps[0].Summary != "go test" || a.ID == "" || a.CreatedAt.IsZero() {
		t.Fatal("bad saved receipt", q, a)
	}
}

func TestSessionStoreSetRemoteSessionIDPersists(t *testing.T) {
	path := filepath.Join(t.TempDir(), "sessions.json")
	st, err := NewSessionStore(path)
	if err != nil {
		t.Fatalf("new store: %v", err)
	}
	sess := st.Create("codex", "Test", "/tmp", "gpt-5.4")
	if err := st.SetRemoteSessionID(sess.ID, "thr_abc123"); err != nil {
		t.Fatalf("set remote id: %v", err)
	}
	reloaded, err := NewSessionStore(path)
	if err != nil {
		t.Fatalf("reload store: %v", err)
	}
	got, ok := reloaded.Get(sess.ID)
	if !ok || got.RemoteSessionID != "thr_abc123" {
		t.Fatalf("expected persisted remote id thr_abc123, got %+v (ok=%v)", got, ok)
	}
}

func TestSessionStorePersistsAssistantThoughtAndToolSteps(t *testing.T) {
	path := filepath.Join(t.TempDir(), "sessions.json")
	st, err := NewSessionStore(path)
	if err != nil {
		t.Fatalf("new store: %v", err)
	}
	sess := st.Create("antigravity", "Trace Test", "/tmp", "gemini")
	steps := []ToolStep{
		{ToolName: "read_file", Summary: "main.go"},
		{ToolName: "run_command", Summary: "go test ./..."},
	}
	if err := st.AppendAssistantMessage(sess.ID, "Done!", "rem_1", "Plan: inspect then test", steps); err != nil {
		t.Fatalf("append assistant: %v", err)
	}
	reloaded, err := NewSessionStore(path)
	if err != nil {
		t.Fatalf("reload store: %v", err)
	}
	got, ok := reloaded.Get(sess.ID)
	if !ok || len(got.Messages) != 1 {
		t.Fatalf("expected 1 persisted message, got %+v", got)
	}
	m := got.Messages[0]
	if m.Thought != "Plan: inspect then test" || len(m.ToolSteps) != 2 || m.ToolSteps[1].ToolName != "run_command" {
		t.Fatalf("unexpected persisted trace: %+v", m)
	}
}

func TestSessionStoreDerivesProjectNameAndAutoUpdatesTitle(t *testing.T) {
	path := filepath.Join(t.TempDir(), "sessions.json")
	st, err := NewSessionStore(path)
	if err != nil {
		t.Fatalf("new store: %v", err)
	}
	sess := st.Create("opencode", "", `C:\Users\admin\Desktop`, "default")
	if sess.ProjectName != "Desktop" {
		t.Fatalf("expected ProjectName Desktop, got %q", sess.ProjectName)
	}
	if err := st.AppendMessage(sess.ID, "user", "Summarize recent commits\nsecond line", ""); err != nil {
		t.Fatalf("append user msg: %v", err)
	}
	reloaded, err := NewSessionStore(path)
	if err != nil {
		t.Fatalf("reload store: %v", err)
	}
	got, ok := reloaded.Get(sess.ID)
	if !ok {
		t.Fatalf("missing session after reload")
	}
	if got.Title != "Summarize recent commits second line" {
		t.Fatalf("expected auto-updated title, got %q", got.Title)
	}
}
