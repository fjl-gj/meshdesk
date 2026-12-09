package main

import (
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestProxyErrorCORSAndAdminIsolation(t *testing.T) {
	hub := NewRelayHub("test-secret", true)

	// 1. Offline /r/ GET -> 502 with exactly one Access-Control-Allow-Origin: *
	reqGet := httptest.NewRequest(http.MethodGet, "/r/offline-node/health", nil)
	recGet := httptest.NewRecorder()
	hub.ServeHTTP(recGet, reqGet)
	if recGet.Code != http.StatusBadGateway {
		t.Fatalf("expected 502 for offline GET, got %d", recGet.Code)
	}
	corsGet := recGet.Header().Values("Access-Control-Allow-Origin")
	if len(corsGet) != 1 || corsGet[0] != "*" {
		t.Fatalf("expected single Access-Control-Allow-Origin=*, got %v", corsGet)
	}
	if cred := recGet.Header().Get("Access-Control-Allow-Credentials"); cred != "" {
		t.Fatalf("Access-Control-Allow-Credentials must be empty, got %q", cred)
	}

	// 2. Offline /r/ OPTIONS -> 204 with exactly one Access-Control-Allow-Origin: *
	reqOpt := httptest.NewRequest(http.MethodOptions, "/r/offline-node/health", nil)
	recOpt := httptest.NewRecorder()
	hub.ServeHTTP(recOpt, reqOpt)
	if recOpt.Code != http.StatusNoContent {
		t.Fatalf("expected 204 for offline OPTIONS, got %d", recOpt.Code)
	}
	corsOpt := recOpt.Header().Values("Access-Control-Allow-Origin")
	if len(corsOpt) != 1 || corsOpt[0] != "*" {
		t.Fatalf("expected single Access-Control-Allow-Origin=*, got %v", corsOpt)
	}

	// 3. Control endpoint /_relay/nodes -> 403 with ZERO CORS headers
	reqAdmin := httptest.NewRequest(http.MethodGet, "/_relay/nodes", nil)
	recAdmin := httptest.NewRecorder()
	hub.ServeHTTP(recAdmin, reqAdmin)
	if recAdmin.Code != http.StatusForbidden {
		t.Fatalf("expected 403 for unauth /_relay/nodes, got %d", recAdmin.Code)
	}
	if corsAdmin := recAdmin.Header().Values("Access-Control-Allow-Origin"); len(corsAdmin) != 0 {
		t.Fatalf("control endpoint must emit 0 CORS headers, got %v", corsAdmin)
	}
}
