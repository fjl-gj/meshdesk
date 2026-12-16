package server

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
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
	apRR := doReq(http.MethodPost, "/local/account/apply-relay", map[string]any{"automatic": true})
	if apRR.Code != 200 || !strings.Contains(apRR.Body.String(), `"applied":true`) ||
		srv.relaySecret != "mdk1.payload.sig" || srv.relayURL != "https://relay.meshdeskai.com" {
		t.Fatalf("apply-relay failed: code=%d url=%s sec=%s body=%s", apRR.Code, srv.relayURL, srv.relaySecret, apRR.Body.String())
	}
	if _, _, err := rs.SetActive(""); err != nil {
		t.Fatal(err)
	}
	srv.applyRelayTarget("", "", "")
	again := doReq(http.MethodPost, "/local/account/apply-relay", map[string]any{"automatic": true})
	if _, active := rs.Active(); active || srv.relayURL != "" || !strings.Contains(again.Body.String(), `"applied":false`) {
		t.Fatal("automatic sign-in reactivated a relay after the user chose LAN mode")
	}
	manual := doReq(http.MethodPost, "/local/account/apply-relay", map[string]string{})
	if manual.Code != http.StatusOK || srv.relayURL != "https://relay.meshdeskai.com" {
		t.Fatal("explicit activation should still work after choosing LAN mode")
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
	srv.SetRelayConfig(off.URL, off.Secret)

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
	if srv.relayURL != gotOff.URL || srv.relaySecret != gotOff.Secret || srv.nodeID != gotOff.NodeID {
		t.Fatal("the running official relay did not receive its renewed credential")
	}
	gotPriv, _ := rs.Get(priv.ID)
	if gotPriv.URL != "http://10.0.0.88:9443" || gotPriv.Secret != "priv-secret" || gotPriv.NodeID != "priv-node" {
		t.Fatalf("private relay was unexpectedly modified: %+v", gotPriv)
	}
}

func TestLocalAccountProtectsPrivateRelay(t *testing.T) {
	const cloud = "https://relay.meshdeskai.com"
	const token = "mdk1.account.renewed"
	tokens := []any{map[string]any{"status": "active", "token": token}}
	for _, tc := range []struct {
		name, url, secret, officialURL string
	}{
		{"self-hosted managed token", "https://private.example", "mdk1.private.token", ""},
		{"ordinary secret at same address", cloud, "private-password", ""},
		{"private before official", "https://private.example", "mdk1.private.token", cloud + "/"},
		{"private before legacy", "https://private.example", "mdk1.private.token", "http://111.229.25.24:9443"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			dir := t.TempDir()
			path := filepath.Join(dir, "relays.json")
			rs := store.NewRelayStore(path)
			private, err := rs.Upsert(store.RelayProfile{
				Name: "MeshDesk Cloud", URL: tc.url, Secret: tc.secret, NodeID: "private",
				SSHHost: "private.example", SSHPort: 2222, SSHUser: "test", SSHKeyPath: "test-key",
			})
			if err != nil {
				t.Fatal(err)
			}
			if _, _, err := rs.SetActive(private.ID); err != nil {
				t.Fatal(err)
			}
			var official store.RelayProfile
			if tc.officialURL != "" {
				official, err = rs.Upsert(store.RelayProfile{
					Name: "Work", URL: tc.officialURL, Secret: "mdk1.old.token", NodeID: "work",
					GhProxy: "https://mirror.example", SSHHost: "work.example",
				})
				if err != nil {
					t.Fatal(err)
				}
			}
			launch := filepath.Join(dir, "launch.json")
			s := &Server{relayStore: rs, launchCfgPath: launch, relayURL: private.URL,
				relaySecret: private.Secret, nodeID: private.NodeID, pairURI: "keep"}

			if changed := s.syncExistingOfficialRelay(cloud, tokens); changed != (official.ID != "") {
				t.Fatalf("unexpected sync result: %v", changed)
			}
			if s.syncExistingOfficialRelay(cloud, tokens) {
				t.Fatal("repeated sync should be a no-op")
			}
			apply := func(automatic bool) {
				t.Helper()
				body, _ := json.Marshal(map[string]any{"relayUrl": cloud, "token": token, "automatic": automatic, "nodeId": "new-node"})
				req := httptest.NewRequest(http.MethodPost, "/local/account/apply-relay", bytes.NewReader(body))
				rr := httptest.NewRecorder()
				s.handleLocalAccountApplyRelay(rr, req)
				if rr.Code != http.StatusOK {
					t.Fatalf("apply returned %d", rr.Code)
				}
			}
			apply(true)
			reloaded := store.NewRelayStore(path)
			if active, ok := reloaded.Active(); !ok || active != private || s.relayURL != private.URL ||
				s.relaySecret != private.Secret || s.nodeID != private.NodeID || s.pairURI != "keep" {
				t.Fatal("automatic account flow altered the private relay or connection")
			}
			if _, err := os.Stat(launch); !os.IsNotExist(err) {
				t.Fatal("automatic account flow touched the private launch configuration")
			}
			if official.ID != "" {
				official.URL, official.Secret = cloud, token
				if got, ok := reloaded.Get(official.ID); !ok || got != official {
					t.Fatal("inactive official profile was not renewed in place")
				}
			}

			apply(false)
			apply(false)
			reloaded = store.NewRelayStore(path)
			if got, ok := reloaded.Get(private.ID); !ok || got != private {
				t.Fatal("explicit activation overwrote the private profile")
			}
			active, ok := reloaded.Active()
			_, items := reloaded.List()
			if !ok || len(items) != 2 || active.ID == private.ID || active.URL != cloud || active.Secret != token ||
				s.relayURL != cloud || s.relaySecret != token || (official.ID != "" && active != official) {
				t.Fatal("explicit activation should select one official profile and preserve its metadata")
			}
			if official.ID == "" && active.NodeID != "new-node" {
				t.Fatal("new relay did not use the requested node ID")
			}
		})
	}
}

func TestLocalAccountRenewalPreservesRuntimeOverride(t *testing.T) {
	dir := t.TempDir()
	rs := store.NewRelayStore(filepath.Join(dir, "relays.json"))
	saved, err := rs.Upsert(store.RelayProfile{URL: "https://relay.meshdeskai.com", Secret: "mdk1.old.token"})
	if err != nil {
		t.Fatal(err)
	}
	if _, _, err := rs.SetActive(saved.ID); err != nil {
		t.Fatal(err)
	}
	s := &Server{relayStore: rs, relayURL: "https://override.example", relaySecret: "mdk1.test.private"}
	tokens := []any{map[string]any{"status": "active", "token": "mdk1.test.renewed"}}
	if !s.syncExistingOfficialRelay(saved.URL, tokens) || s.relayURL != "https://override.example" || s.relaySecret != "mdk1.test.private" {
		t.Fatal("renewal should update the saved profile without replacing the runtime override")
	}
}
