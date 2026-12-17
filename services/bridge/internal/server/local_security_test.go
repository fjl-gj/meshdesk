package server

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/security"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/store"
)

func newTestLocalServer(t *testing.T) *Server {
	t.Helper()
	dir := t.TempDir()
	auth, err := security.NewAuthManager(dir + "/auth.json")
	if err != nil {
		t.Fatalf("NewAuthManager: %v", err)
	}
	reg := provider.NewRegistry()
	reg.Register(provider.NewOpenCodeProvider())
	st, err := store.NewSessionStore(dir + "/sessions.json")
	if err != nil {
		t.Fatalf("NewSessionStore: %v", err)
	}
	return New("test-host", []string{dir}, "0.12.17", auth, reg, st)
}

func TestLocalControlSecuritySEC01(t *testing.T) {
	srv := newTestLocalServer(t)

	// 1. /local/* MUST NOT return wildcard Access-Control-Allow-Origin: *
	req := httptest.NewRequest(http.MethodGet, "http://127.0.0.1:7890/local/state", nil)
	req.RemoteAddr = "127.0.0.1:54321"
	req.Header.Set("Origin", "https://evil.example")
	rec := httptest.NewRecorder()
	srv.ServeHTTP(rec, req)
	if rec.Code != http.StatusForbidden {
		t.Fatalf("expected 403 for cross-origin /local/state, got %d", rec.Code)
	}
	if rec.Header().Get("Access-Control-Allow-Origin") == "*" {
		t.Fatal("wildcard CORS leaked onto /local/* endpoint")
	}

	// 2. DNS-rebinding Host header MUST be blocked
	req = httptest.NewRequest(http.MethodGet, "http://evil.rebind:7890/local/state", nil)
	req.RemoteAddr = "127.0.0.1:54321"
	req.Host = "evil.rebind:7890"
	req.Header.Set("X-MeshDesk-Local-Token", srv.LocalToken())
	rec = httptest.NewRecorder()
	srv.ServeHTTP(rec, req)
	if rec.Code != http.StatusForbidden {
		t.Fatalf("expected 403 for non-loopback Host header, got %d", rec.Code)
	}

	// 3. Missing local session token MUST be rejected with 403
	req = httptest.NewRequest(http.MethodGet, "http://127.0.0.1:7890/local/state", nil)
	req.RemoteAddr = "127.0.0.1:54321"
	rec = httptest.NewRecorder()
	srv.ServeHTTP(rec, req)
	if rec.Code != http.StatusForbidden {
		t.Fatalf("expected 403 without local token, got %d", rec.Code)
	}

	// 4. GET /ui injects meta token and allows subsequent /local/state with token
	req = httptest.NewRequest(http.MethodGet, "http://127.0.0.1:7890/ui", nil)
	req.RemoteAddr = "127.0.0.1:54321"
	rec = httptest.NewRecorder()
	srv.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), srv.LocalToken()) {
		t.Fatalf("expected /ui to return 200 with injected local token (status=%d)", rec.Code)
	}

	req = httptest.NewRequest(http.MethodGet, "http://127.0.0.1:7890/local/state", nil)
	req.RemoteAddr = "127.0.0.1:54321"
	req.Header.Set("X-MeshDesk-Local-Token", srv.LocalToken())
	rec = httptest.NewRecorder()
	srv.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 with valid local token, got %d: %s", rec.Code, rec.Body.String())
	}

	// 5. Second-instance /local/window/show still works from loopback without token
	req = httptest.NewRequest(http.MethodPost, "http://127.0.0.1:7890/local/window/show", nil)
	req.RemoteAddr = "127.0.0.1:54321"
	rec = httptest.NewRecorder()
	srv.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 for local window show, got %d", rec.Code)
	}

	// 6. POST /local/sessions creates a session with derived projectName
	req = httptest.NewRequest(http.MethodPost, "http://127.0.0.1:7890/local/sessions", strings.NewReader(`{"providerId":"opencode"}`))
	req.RemoteAddr = "127.0.0.1:54321"
	req.Header.Set("X-MeshDesk-Local-Token", srv.LocalToken())
	req.Header.Set("Content-Type", "application/json")
	rec = httptest.NewRecorder()
	srv.ServeHTTP(rec, req)
	if rec.Code != http.StatusCreated || !strings.Contains(rec.Body.String(), `"providerId":"opencode"`) {
		t.Fatalf("expected 201 from POST /local/sessions, got %d: %s", rec.Code, rec.Body.String())
	}

	// 7. GET /local/sessions/{id}/stream rejects missing token and accepts ?token= for EventSource
	req = httptest.NewRequest(http.MethodGet, "http://127.0.0.1:7890/local/sessions/s_missing/stream", nil)
	req.RemoteAddr = "127.0.0.1:54321"
	rec = httptest.NewRecorder()
	srv.ServeHTTP(rec, req)
	if rec.Code != http.StatusForbidden {
		t.Fatalf("expected 403 for stream without token, got %d", rec.Code)
	}

	req = httptest.NewRequest(http.MethodGet, "http://127.0.0.1:7890/local/sessions/s_missing/stream?token="+srv.LocalToken(), nil)
	req.RemoteAddr = "127.0.0.1:54321"
	rec = httptest.NewRecorder()
	srv.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"type":"idle"`) {
		t.Fatalf("expected 200 SSE idle for stream with query token, got %d: %s", rec.Code, rec.Body.String())
	}

	// 8. GET /local/devices returns no-store JSON and allows Wails origin cross-site loopback while blocking external origins
	req = httptest.NewRequest(http.MethodGet, "http://127.0.0.1:7890/local/devices", nil)
	req.RemoteAddr = "127.0.0.1:54321"
	req.Header.Set("Origin", "http://wails.localhost")
	req.Header.Set("Sec-Fetch-Site", "cross-site")
	req.Header.Set("X-MeshDesk-Local-Token", srv.LocalToken())
	rec = httptest.NewRecorder()
	srv.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK || rec.Header().Get("Cache-Control") != "no-store" || rec.Header().Get("Access-Control-Allow-Origin") != "http://wails.localhost" {
		t.Fatalf("expected 200 no-store with Wails CORS, got %d cc=%q acao=%q body=%s", rec.Code, rec.Header().Get("Cache-Control"), rec.Header().Get("Access-Control-Allow-Origin"), rec.Body.String())
	}

	req = httptest.NewRequest(http.MethodGet, "http://127.0.0.1:7890/local/devices", nil)
	req.RemoteAddr = "127.0.0.1:54321"
	req.Header.Set("Origin", "https://evil.example")
	req.Header.Set("Sec-Fetch-Site", "cross-site")
	req.Header.Set("X-MeshDesk-Local-Token", srv.LocalToken())
	rec = httptest.NewRecorder()
	srv.ServeHTTP(rec, req)
	if rec.Code != http.StatusForbidden {
		t.Fatalf("expected 403 for external origin, got %d", rec.Code)
	}
}
