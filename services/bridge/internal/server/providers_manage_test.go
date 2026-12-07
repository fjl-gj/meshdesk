package server

import (
	"bytes"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/security"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/store"
)

func TestResolveInstallCommandWhitelist(t *testing.T) {
	for _, bad := range []string{"", "rm -rf /", "antigravity", "custom-acp", "unknown-cli"} {
		if _, _, _, err := resolveNpmInstallArgs(bad, true); err == nil {
			t.Fatalf("expected error for disallowed install target %q", bad)
		}
	}
}

func TestLocalProviderManageLoopbackOnly(t *testing.T) {
	tmp := t.TempDir()
	auth, err := security.NewAuthManager(filepath.Join(tmp, "auth"))
	if err != nil {
		t.Fatal(err)
	}
	st, _ := store.NewSessionStore(filepath.Join(tmp, "sessions.json"))
	reg := provider.NewRegistry(provider.NewCodexProvider(), provider.NewClaudeProvider())
	srv := New("test-box", []string{tmp}, "0.12.10-test", auth, reg, st)

	req := httptest.NewRequest(http.MethodPost, "/local/providers/install", bytes.NewBufferString(`{"id":"codex"}`))
	req.RemoteAddr = "203.0.113.9:54321"
	rec := httptest.NewRecorder()
	srv.ServeHTTP(rec, req)
	if rec.Code != http.StatusForbidden {
		t.Fatalf("expected 403 for non-loopback install request, got %d", rec.Code)
	}

	req2 := httptest.NewRequest(http.MethodGet, "http://127.0.0.1:7890/local/providers/env", nil)
	req2.RemoteAddr = "127.0.0.1:54321"
	req2.Header.Set("X-MeshDesk-Local-Token", srv.LocalToken())
	rec2 := httptest.NewRecorder()
	srv.ServeHTTP(rec2, req2)
	if rec2.Code != http.StatusOK || !strings.Contains(rec2.Body.String(), `"tools"`) {
		t.Fatalf("expected 200 env response on loopback, got %d: %s", rec2.Code, rec2.Body.String())
	}
}
