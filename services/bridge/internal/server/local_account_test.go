package server

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/store"
)

func TestLocalAccountLoginAndApplyRelay(t *testing.T) {
	mockAcct := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/account-api/status":
			writePlainJSON(w, 200, map[string]any{"smtpConfigured": true, "relayUrl": "https://relay.meshdeskai.com"})
		case "/account-api/auth/login":
			writePlainJSON(w, 200, map[string]any{
				"ok":           true,
				"sessionToken": "sess_test_123456",
				"user":         map[string]any{"id": "u_1", "email": "dev@example.com", "plan": "pro"},
			})
		case "/account-api/auth/me":
			if r.Header.Get("Authorization") != "Bearer sess_test_123456" {
				writePlainJSON(w, 401, map[string]string{"error": "unauth"})
				return
			}
			writePlainJSON(w, 200, map[string]any{
				"authenticated": true,
				"user":          map[string]any{"id": "u_1", "email": "dev@example.com", "plan": "pro"},
				"vaultVersion":  2,
			})
		case "/account-api/tokens":
			writePlainJSON(w, 200, map[string]any{
				"relayUrl": "https://relay.meshdeskai.com",
				"tokens":   []map[string]any{{"id": 1, "token": "mdk1.payload.sig", "tokenTail": "ad.sig", "status": "active"}},
			})
		case "/account-api/auth/logout":
			writePlainJSON(w, 200, map[string]any{"ok": true})
		default:
			http.NotFound(w, r)
		}
	}))
	defer mockAcct.Close()
	t.Setenv("MESHDESK_ACCOUNT_URL", mockAcct.URL)

	tmpDir := t.TempDir()
	srv := New("", nil, "test", nil, nil, nil)
	srv.localToken = "tok123"
	rs := store.NewRelayStore(filepath.Join(tmpDir, "relays.json"))
	srv.SetRelayManager(nil, rs, "node-a", filepath.Join(tmpDir, "launch.json"))

	doReq := func(method, path string, body any) *httptest.ResponseRecorder {
		var buf bytes.Buffer
		if body != nil {
			_ = json.NewEncoder(&buf).Encode(body)
		}
		req := httptest.NewRequest(method, "http://127.0.0.1:8787"+path, &buf)
		req.RemoteAddr = "127.0.0.1:54321"
		req.Header.Set("X-MeshDesk-Local-Token", "tok123")
		rr := httptest.NewRecorder()
		srv.handleLocalRequest(rr, req)
		return rr
	}

	rr := doReq(http.MethodPost, "/local/account/login", map[string]string{"email": "dev@example.com", "password": "Password123"})
	if rr.Code != 200 || strings.Contains(rr.Body.String(), "sess_test_123456") {
		t.Fatalf("unexpected login resp: code=%d body=%s", rr.Code, rr.Body.String())
	}
	stRR := doReq(http.MethodGet, "/local/account/state", nil)
	if stRR.Code != 200 || !strings.Contains(stRR.Body.String(), `"loggedIn":true`) {
		t.Fatalf("unexpected state resp: code=%d body=%s", stRR.Code, stRR.Body.String())
	}
	apRR := doReq(http.MethodPost, "/local/account/apply-relay", map[string]string{})
	if apRR.Code != 200 || srv.relaySecret != "mdk1.payload.sig" || srv.relayURL != "https://relay.meshdeskai.com" {
		t.Fatalf("apply-relay failed: code=%d url=%s sec=%s body=%s", apRR.Code, srv.relayURL, srv.relaySecret, apRR.Body.String())
	}
	loRR := doReq(http.MethodPost, "/local/account/logout", map[string]string{})
	if loRR.Code != 200 {
		t.Fatalf("logout failed: %d", loRR.Code)
	}
	st2 := doReq(http.MethodGet, "/local/account/state", nil)
	if !strings.Contains(st2.Body.String(), `"loggedIn":false`) {
		t.Fatalf("expected logged out state, got %s", st2.Body.String())
	}
}


func TestLocalAccountAutoMergeUpdatesOfficialPreservingPrivateRelay(t *testing.T) {
	mockAcct := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/account-api/status":
			writePlainJSON(w, 200, map[string]any{"smtpConfigured": true, "relayUrl": "https://relay.meshdeskai.com"})
		case "/account-api/auth/login":
			writePlainJSON(w, 200, map[string]any{
				"ok": true, "sessionToken": "sess_merge_1",
				"user": map[string]any{"id": "u_m1", "email": "m@example.com", "plan": "pro"},
			})
		case "/account-api/auth/me":
			writePlainJSON(w, 200, map[string]any{
				"authenticated": true,
				"user":          map[string]any{"id": "u_m1", "email": "m@example.com", "plan": "pro"},
			})
		case "/account-api/tokens":
			writePlainJSON(w, 200, map[string]any{
				"relayUrl": "https://relay.meshdeskai.com",
				"tokens": []map[string]any{
					{"id": 2, "token": "mdk1.merged.pro17d", "status": "active"},
					{"id": 1, "token": "mdk1.old.trial", "status": "superseded"},
				},
			})
		default:
			http.NotFound(w, r)
		}
	}))
	defer mockAcct.Close()
	t.Setenv("MESHDESK_ACCOUNT_URL", mockAcct.URL)

	tmpDir := t.TempDir()
	srv := New("", nil, "test", nil, nil, nil)
	srv.localToken = "tok-merge"
	rs := store.NewRelayStore(filepath.Join(tmpDir, "relays.json"))
	off, _ := rs.Upsert(store.RelayProfile{Name: "MeshDesk Cloud", URL: "http://111.229.25.24:9443", Secret: "mdk1.old.trial", NodeID: "chrisfang"})
	priv, _ := rs.Upsert(store.RelayProfile{Name: "MyPrivate", URL: "http://10.0.0.88:9443", Secret: "priv-secret", NodeID: "priv-node"})
	_, _, _ = rs.SetActive(off.ID)
	srv.SetRelayManager(nil, rs, "chrisfang", filepath.Join(tmpDir, "launch.json"))

	doReq := func(method, path string, body any) *httptest.ResponseRecorder {
		var buf bytes.Buffer
		if body != nil {
			_ = json.NewEncoder(&buf).Encode(body)
		}
		req := httptest.NewRequest(method, "http://127.0.0.1:8787"+path, &buf)
		req.RemoteAddr = "127.0.0.1:54321"
		req.Header.Set("X-MeshDesk-Local-Token", "tok-merge")
		rr := httptest.NewRecorder()
		srv.handleLocalRequest(rr, req)
		return rr
	}

	if rr := doReq(http.MethodPost, "/local/account/login", map[string]string{"email": "m@example.com", "password": "pw"}); rr.Code != 200 {
		t.Fatalf("login failed: %d %s", rr.Code, rr.Body.String())
	}
	stRR := doReq(http.MethodGet, "/local/account/state", nil)
	if stRR.Code != 200 || !strings.Contains(stRR.Body.String(), `"relayAutoSynced":true`) {
		t.Fatalf("expected relayAutoSynced=true, got %d %s", stRR.Code, stRR.Body.String())
	}
	_, list := rs.List()
	if len(list) != 2 {
		t.Fatalf("expected 2 relays (no duplicates), got %+v", list)
	}
	gotOff, _ := rs.Get(off.ID)
	if gotOff.URL != "https://relay.meshdeskai.com" || gotOff.Secret != "mdk1.merged.pro17d" || gotOff.NodeID != "chrisfang" {
		t.Fatalf("official relay not merged in-place cleanly: %+v", gotOff)
	}
	gotPriv, _ := rs.Get(priv.ID)
	if gotPriv.URL != "http://10.0.0.88:9443" || gotPriv.Secret != "priv-secret" || gotPriv.NodeID != "priv-node" {
		t.Fatalf("private relay was unexpectedly modified: %+v", gotPriv)
	}
}
