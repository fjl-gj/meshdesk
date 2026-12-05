package server

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/security"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/store"
)

func TestSyncStoreAndCacheFlushPersistence(t *testing.T) {
	dir := t.TempDir()
	auth, err := security.NewAuthManager(dir)
	if err != nil {
		t.Fatalf("auth init: %v", err)
	}
	st, err := store.NewSessionStore(filepath.Join(dir, "sessions.json"))
	if err != nil {
		t.Fatalf("store init: %v", err)
	}
	srv := New("test-pc", []string{dir}, "0.12.5", auth, provider.NewRegistry(), st)
	srv.brainDir = ""
	srv.codexIdx = nil
	srv.claudeIdx = nil
	srv.dshIdx = nil
	srv.workbuddyIdx = nil
	srv.SetGatewayDataDir(dir)

	watched := []string{"agy_123", "cdx_456"}
	tpls := []store.PromptTemplateItem{{ID: "t1", Title: "Review", Prompt: "Check diff"}}
	next, err := srv.applySyncPatch(syncPatchBody{
		PromptTemplates: &tpls,
		WatchedSessions: &watched,
	}, "mobile")
	if err != nil {
		t.Fatalf("applySyncPatch: %v", err)
	}
	if len(next.WatchedSessions) != 2 || len(next.PromptTemplates) != 1 {
		t.Fatalf("unexpected sync state: %+v", next)
	}

	res := srv.flushAllCachesToDisk("desktop")
	if res["ok"] != true {
		t.Fatalf("expected ok=true, got %+v", res)
	}
	for _, fname := range []string{"workspace_sync.json", "sessions_cache.json"} {
		if _, err := os.Stat(filepath.Join(dir, fname)); err != nil {
			t.Fatalf("expected %s to exist on disk: %v", fname, err)
		}
	}

	// Re-open in a fresh Server instance to confirm disk reload works cleanly.
	srv2 := New("test-pc", []string{dir}, "0.12.5", auth, provider.NewRegistry(), st)
	srv2.SetGatewayDataDir(dir)
	reloaded := srv2.getSyncState()
	if len(reloaded.WatchedSessions) != 2 || len(reloaded.PromptTemplates) != 1 {
		t.Fatalf("reloaded sync mismatch: %+v", reloaded)
	}
}
