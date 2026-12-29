package store

import (
	"bytes"
	"os"
	"path/filepath"
	"testing"
)

func TestSessionStorePreservesInvalidInput(t *testing.T) {
	path := filepath.Join(t.TempDir(), "sessions.json")
	for _, text := range []string{"", "null", "[null]", `[{"id":"a"},{"id":"a"}]`, `[{"id":"abc"`} {
		if err := os.WriteFile(path, []byte(text), 0600); err != nil {
			t.Fatal(err)
		}
		if db, err := NewSessionStore(path); err == nil || db != nil {
			t.Fatal("accepted invalid session store")
		}
		if raw, _ := os.ReadFile(path); string(raw) != text {
			t.Fatal("overwrote invalid file")
		}
	}
	if _, err := NewSessionStore(t.TempDir()); err == nil {
		t.Fatal("unreadable input treated as absent")
	}
}
func TestSessionStoreAtomicFailureAndBackup(t *testing.T) {
	path := filepath.Join(t.TempDir(), "sessions.json")
	db, err := NewSessionStore(path)
	if err != nil {
		t.Fatal(err)
	}
	s, err := db.CreateSession("unit", "one", "dir", "", SessionOptions{PermissionMode: "supervised"})
	if err != nil {
		t.Fatal(err)
	}
	prior, _ := os.ReadFile(path)
	// Simulate a rotation failure independent of platform or root privileges.
	if err := os.Mkdir(path+".bak", 0700); err != nil {
		t.Fatal(err)
	}
	if db.Create("unit", "fail", "dir", "") != nil || db.Delete(s.ID) == nil || db.AppendMessage(s.ID, "user", "lost", "") == nil || db.SetPermissionMode(s.ID, "full_access") || db.SetRemoteSessionID(s.ID, "late") == nil {
		t.Fatal("reported success")
	}
	got, ok := db.Get(s.ID)
	if !ok || len(got.Messages) != 0 || len(db.List()) != 1 || got.PermissionMode != "supervised" || got.RemoteSessionID != "" {
		t.Fatal("failed mutation leaked")
	}
	if current, _ := os.ReadFile(path); !bytes.Equal(prior, current) {
		t.Fatal("lost previous snapshot")
	}
	if err := os.Remove(path + ".bak"); err != nil {
		t.Fatal(err)
	}
	if err := db.AppendMessage(s.ID, "user", "kept", ""); err != nil {
		t.Fatal(err)
	}
	backup, err := NewSessionStore(path + ".bak")
	if err != nil || !backup.Has(s.ID) {
		t.Fatal("backup missing", err)
	}
	if err := os.WriteFile(path, []byte("broken"), 0600); err != nil {
		t.Fatal(err)
	}
	if db.Delete(s.ID) == nil {
		t.Fatal("ignored external corruption")
	}
	if raw, _ := os.ReadFile(path); string(raw) != "broken" {
		t.Fatal("lost original")
	}
	raw, _ := os.ReadFile(path + ".bak")
	if err := replaceStoreFile(path, raw); err != nil {
		t.Fatal(err)
	}
	restored, err := NewSessionStore(path)
	if err != nil || !restored.Has(s.ID) {
		t.Fatal("failed to recover backup")
	}
}
