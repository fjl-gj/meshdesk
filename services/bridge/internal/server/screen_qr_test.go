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
	"github.com/fjl-gj/meshdesk/services/bridge/internal/screenqr"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/security"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/store"
)

func callE2EE(t *testing.T, srv *Server, method, path, devID, nonce string, shared []byte) (int, []byte) {
	t.Helper()
	ts := strconv.FormatInt(time.Now().UnixMilli(), 10)
	req := httptest.NewRequest(method, path, nil)
	req.Header.Set("X-MeshDesk-Device", devID)
	req.Header.Set("X-MeshDesk-Ts", ts)
	req.Header.Set("X-MeshDesk-Nonce", nonce)
	req.Header.Set("X-MeshDesk-Sig", e2ee.ComputeProof(shared, method+"\n"+path+"\n"+ts+"\n"+nonce))
	rec := httptest.NewRecorder()
	srv.ServeHTTP(rec, req)
	var env e2ee.Envelope
	if err := json.Unmarshal(rec.Body.Bytes(), &env); err != nil {
		t.Fatalf("%s %s non-envelope body=%s", method, path, rec.Body.String())
	}
	aad := []byte(fmt.Sprintf("%s|%s|%s|%s", devID, ts, method, path))
	plain, err := e2ee.Decrypt(shared, env, aad)
	if err != nil {
		t.Fatalf("%s %s decrypt failed: %v", method, path, err)
	}
	return rec.Code, plain
}

func TestScreenQRScanAndWeixinStatusE2EE(t *testing.T) {
	tmp := t.TempDir()
	auth, err := security.NewAuthManager(filepath.Join(tmp, "auth"))
	if err != nil {
		t.Fatal(err)
	}
	st, err := store.NewSessionStore(filepath.Join(tmp, "sessions.json"))
	if err != nil {
		t.Fatal(err)
	}
	srv := New("TestPC", []string{tmp}, "0.13.0", auth, provider.NewRegistry(), st)
	srv.screenQRScanner = func() (*screenqr.ScanResult, error) {
		return &screenqr.ScanResult{
			CapturedAt:   "2026-12-15T10:00:00Z",
			ScreenWidth:  1920,
			ScreenHeight: 1080,
			Codes: []screenqr.DetectedQR{{
				Index: 1, Content: "https://cloud.tencent.com/login?code=123",
				Kind: "oauth_url", Label: "平台登录授权链接", IsURL: true, PNGBase64: "iVBORw0KGgo=",
			}},
		}, nil
	}

	code, _ := auth.IssuePairCode(time.Minute)
	cliPriv, _ := e2ee.GenerateKeyPair()
	shared, err := e2ee.DeriveSharedKey(cliPriv, auth.PublicKeyB64(), code)
	if err != nil {
		t.Fatal(err)
	}
	devID := "phone-qr-1"
	pairBody, _ := json.Marshal(map[string]string{
		"deviceId": devID, "deviceName": "TestPhone",
		"clientPub": e2ee.EncodeKey(cliPriv.PublicKey().Bytes()),
		"pairCode":  code,
		"proof":     e2ee.ComputeProof(shared, fmt.Sprintf("pair:%s:%s", devID, code)),
	})
	rec := httptest.NewRecorder()
	srv.ServeHTTP(rec, httptest.NewRequest(http.MethodPost, "/api/v1/pair", bytes.NewReader(pairBody)))
	if rec.Code != http.StatusOK {
		t.Fatalf("pair failed: %d %s", rec.Code, rec.Body.String())
	}

	// 1. POST /api/v1/screen/qr-scan
	httpCode, plain := callE2EE(t, srv, http.MethodPost, "/api/v1/screen/qr-scan", devID, "qr-nonce-1", shared)
	if httpCode != http.StatusOK {
		t.Fatalf("qr-scan code=%d plain=%s", httpCode, string(plain))
	}
	var scanRes screenqr.ScanResult
	if err := json.Unmarshal(plain, &scanRes); err != nil || len(scanRes.Codes) != 1 || scanRes.Codes[0].Kind != "oauth_url" {
		t.Fatalf("unexpected scanRes: %+v err=%v", scanRes, err)
	}

	// 2. GET /api/v1/weixin/status
	httpCode2, plain2 := callE2EE(t, srv, http.MethodGet, "/api/v1/weixin/status", devID, "qr-nonce-2", shared)
	if httpCode2 != http.StatusOK {
		t.Fatalf("weixin/status code=%d plain=%s", httpCode2, string(plain2))
	}
	var wxRes map[string]any
	if err := json.Unmarshal(plain2, &wxRes); err != nil || wxRes["state"] != "idle" {
		t.Fatalf("expected state=idle, got %+v err=%v", wxRes, err)
	}
}
