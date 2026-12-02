package server

import (
	"bytes"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strconv"
	"testing"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/e2ee"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/security"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/store"
)

func TestE2EESecurityFlow(t *testing.T) {
	tmp := t.TempDir()
	allowed := filepath.Join(tmp, "allowed_repo")
	auth, err := security.NewAuthManager(filepath.Join(tmp, "auth"))
	if err != nil {
		t.Fatal(err)
	}
	st, _ := store.NewSessionStore(filepath.Join(tmp, "sessions.json"))
	reg := provider.NewRegistry(provider.NewCodexProvider(), provider.NewAntigravityProvider())
	srv := New("test-box", []string{allowed}, "0.3.0-test", auth, reg, st)

	code, _ := auth.IssuePairCode(time.Minute)
	clientPriv, _ := e2ee.GenerateKeyPair()
	clientPub := e2ee.EncodeKey(clientPriv.PublicKey().Bytes())
	shared, err := e2ee.DeriveSharedKey(clientPriv, auth.PublicKeyB64(), code)
	if err != nil {
		t.Fatal(err)
	}

	devID := "phone-001"
	pairBody, _ := json.Marshal(map[string]string{
		"deviceId":   devID,
		"deviceName": "Pixel",
		"clientPub":  clientPub,
		"pairCode":   code,
		"proof":      e2ee.ComputeProof(shared, fmt.Sprintf("pair:%s:%s", devID, code)),
	})
	rec := httptest.NewRecorder()
	srv.ServeHTTP(rec, httptest.NewRequest(http.MethodPost, "/api/v1/pair", bytes.NewReader(pairBody)))
	if rec.Code != http.StatusOK {
		t.Fatalf("pair failed: %d %s", rec.Code, rec.Body.String())
	}

	// Second use of same one-time code must fail.
	rec2 := httptest.NewRecorder()
	srv.ServeHTTP(rec2, httptest.NewRequest(http.MethodPost, "/api/v1/pair", bytes.NewReader(pairBody)))
	if rec2.Code != http.StatusUnauthorized {
		t.Fatalf("expected one-time code rejection, got %d", rec2.Code)
	}

	// Authenticated E2EE /health request.
	ts := strconv.FormatInt(time.Now().UnixMilli(), 10)
	nonce := "nonce-12345678"
	req := httptest.NewRequest(http.MethodGet, "/health", nil)
	req.Header.Set("X-MeshDesk-Device", devID)
	req.Header.Set("X-MeshDesk-Ts", ts)
	req.Header.Set("X-MeshDesk-Nonce", nonce)
	req.Header.Set("X-MeshDesk-Sig", e2ee.ComputeProof(shared, "GET\n/health\n"+ts+"\n"+nonce))

	hRec := httptest.NewRecorder()
	srv.ServeHTTP(hRec, req)
	if hRec.Code != http.StatusOK {
		t.Fatalf("health failed: %d %s", hRec.Code, hRec.Body.String())
	}
	if bytes.Contains(hRec.Body.Bytes(), []byte("test-box")) {
		t.Fatal("health response leaked plaintext!")
	}
	var env e2ee.Envelope
	if err := json.Unmarshal(hRec.Body.Bytes(), &env); err != nil {
		t.Fatal(err)
	}
	aad := []byte(fmt.Sprintf("%s|%s|GET|/health", devID, ts))
	plain, err := e2ee.Decrypt(shared, env, aad)
	if err != nil || !bytes.Contains(plain, []byte("test-box")) {
		t.Fatalf("decrypt health failed: %v %s", err, string(plain))
	}

	// Replay with same nonce must fail.
	replayRec := httptest.NewRecorder()
	srv.ServeHTTP(replayRec, req)
	if replayRec.Code != http.StatusUnauthorized {
		t.Fatalf("expected replay rejection, got %d", replayRec.Code)
	}

	// Directory traversal outside whitelist must be blocked (403).
	ts2 := strconv.FormatInt(time.Now().UnixMilli(), 10)
	nonce2 := "nonce-22345678"
	aad2 := []byte(fmt.Sprintf("%s|%s|POST|/api/v1/sessions", devID, ts2))
	badPlain, _ := json.Marshal(map[string]string{
		"providerId": "codex",
		"title":      "escape",
		"workdir":    filepath.Join(tmp, "other_secret_dir"),
	})
	badEnv, _ := e2ee.Encrypt(shared, badPlain, aad2)
	badBytes, _ := json.Marshal(badEnv)
	badReq := httptest.NewRequest(http.MethodPost, "/api/v1/sessions", bytes.NewReader(badBytes))
	badReq.Header.Set("X-MeshDesk-Device", devID)
	badReq.Header.Set("X-MeshDesk-Ts", ts2)
	badReq.Header.Set("X-MeshDesk-Nonce", nonce2)
	badReq.Header.Set("X-MeshDesk-Sig", e2ee.ComputeProof(shared, "POST\n/api/v1/sessions\n"+ts2+"\n"+nonce2))
	badRec := httptest.NewRecorder()
	srv.ServeHTTP(badRec, badReq)
	if badRec.Code != http.StatusForbidden {
		t.Fatalf("expected 403 for outside whitelist workdir, got %d", badRec.Code)
	}

	// Revoked device must fail immediately.
	auth.Revoke(devID)
	ts3 := strconv.FormatInt(time.Now().UnixMilli(), 10)
	nonce3 := "nonce-32345678"
	revReq := httptest.NewRequest(http.MethodGet, "/health", nil)
	revReq.Header.Set("X-MeshDesk-Device", devID)
	revReq.Header.Set("X-MeshDesk-Ts", ts3)
	revReq.Header.Set("X-MeshDesk-Nonce", nonce3)
	revReq.Header.Set("X-MeshDesk-Sig", e2ee.ComputeProof(shared, "GET\n/health\n"+ts3+"\n"+nonce3))
	revRec := httptest.NewRecorder()
	srv.ServeHTTP(revRec, revReq)
	if revRec.Code != http.StatusUnauthorized {
		t.Fatalf("expected 401 after revoke, got %d", revRec.Code)
	}
}
