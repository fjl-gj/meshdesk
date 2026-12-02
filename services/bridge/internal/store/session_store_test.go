package store

import (
	"path/filepath"
	"testing"
)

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
