package server

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/security"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/store"
)

func TestLocalWeixinEndpointsSecurityAndLifecycle(t *testing.T) {
	dir := t.TempDir()
	auth, err := security.NewAuthManager(dir + "/auth.json")
	if err != nil {
		t.Fatalf("auth: %v", err)
	}
	st, err := store.NewSessionStore(dir + "/sessions.json")
	if err != nil {
		t.Fatalf("store: %v", err)
	}
	srv := New("TestPC", []string{dir}, "0.13.0", auth, provider.NewRegistry(), st)
	srv.InitWeixinBot(dir)
	defer srv.StopWeixinBot()

	// 1. Missing local token rejected.
	req := httptest.NewRequest(http.MethodGet, "http://127.0.0.1:7890/local/weixin/status", nil)
	req.RemoteAddr = "127.0.0.1:54321"
	rec := httptest.NewRecorder()
	srv.ServeHTTP(rec, req)
	if rec.Code != http.StatusForbidden {
		t.Fatalf("expected 403 without token, got %d", rec.Code)
	}

	// 2. Valid token returns idle status.
	req2 := httptest.NewRequest(http.MethodGet, "http://127.0.0.1:7890/local/weixin/status", nil)
	req2.RemoteAddr = "127.0.0.1:54321"
	req2.Header.Set("X-MeshDesk-Local-Token", srv.LocalToken())
	rec2 := httptest.NewRecorder()
	srv.ServeHTTP(rec2, req2)
	if rec2.Code != http.StatusOK {
		t.Fatalf("expected 200 status, got %d: %s", rec2.Code, rec2.Body.String())
	}
	var body map[string]any
	if err := json.Unmarshal(rec2.Body.Bytes(), &body); err != nil || body["state"] != "idle" {
		t.Fatalf("unexpected status body: %s", rec2.Body.String())
	}

	// 3. QR PNG accepts query token and returns 404 when no active QR.
	req3 := httptest.NewRequest(http.MethodGet, "http://127.0.0.1:7890/local/weixin/qr.png?token="+srv.LocalToken(), nil)
	req3.RemoteAddr = "127.0.0.1:54321"
	rec3 := httptest.NewRecorder()
	srv.ServeHTTP(rec3, req3)
	if rec3.Code != http.StatusNotFound {
		t.Fatalf("expected 404 when QR not generated, got %d", rec3.Code)
	}

	// 4. Disconnect succeeds cleanly.
	req4 := httptest.NewRequest(http.MethodPost, "http://127.0.0.1:7890/local/weixin/disconnect", nil)
	req4.RemoteAddr = "127.0.0.1:54321"
	req4.Header.Set("X-MeshDesk-Local-Token", srv.LocalToken())
	rec4 := httptest.NewRecorder()
	srv.ServeHTTP(rec4, req4)
	if rec4.Code != http.StatusOK {
		t.Fatalf("expected 200 disconnect, got %d", rec4.Code)
	}
}
