package server

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strconv"
	"testing"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/e2ee"
)

func TestValidatePreviewPortGuards(t *testing.T) {
	s := &Server{listenPort: 7890}
	for _, bad := range []int{0, 22, 80, 443, 7890, 3389, 3306, 6379, 70000} {
		if err := s.validatePreviewPort(bad); err == nil {
			t.Fatalf("expected port %d to be blocked", bad)
		}
	}
	for _, ok := range []int{3000, 5173, 8788, 9000} {
		if err := s.validatePreviewPort(ok); err != nil {
			t.Fatalf("expected port %d to be allowed, got: %v", ok, err)
		}
	}
}

func TestHandlePreviewHTTPProxiesLoopbackEncrypted(t *testing.T) {
	up := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/redirect" {
			w.Header().Set("Location", "http://"+r.Host+"/target?ok=1")
			w.WriteHeader(http.StatusFound)
			return
		}
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		_, _ = w.Write([]byte("<h1>MeshDesk Preview OK</h1>"))
	}))
	defer up.Close()

	u, _ := url.Parse(up.URL)
	port, _ := strconv.Atoi(u.Port())
	s := &Server{listenPort: 7890}
	key := bytes.Repeat([]byte{0x5A}, 32)
	aad := []byte("POST|/api/v1/preview/http|1|n")

	callPreview := func(path string) previewHTTPResp {
		plain, _ := json.Marshal(previewHTTPReq{Port: port, Method: "GET", Path: path})
		env, _ := e2ee.Encrypt(key, plain, aad)
		raw, _ := json.Marshal(env)
		req := httptest.NewRequest(http.MethodPost, "/api/v1/preview/http", bytes.NewReader(raw))
		ctx := context.WithValue(req.Context(), ctxSharedKey, key)
		ctx = context.WithValue(ctx, ctxReqAAD, aad)
		rec := httptest.NewRecorder()
		s.handlePreviewHTTP(rec, req.WithContext(ctx))
		if rec.Code != http.StatusOK {
			t.Fatalf("preview %s failed: %d %s", path, rec.Code, rec.Body.String())
		}
		var respEnv e2ee.Envelope
		_ = json.Unmarshal(rec.Body.Bytes(), &respEnv)
		dec, err := e2ee.Decrypt(key, respEnv, aad)
		if err != nil {
			t.Fatalf("decrypt preview response: %v", err)
		}
		var out previewHTTPResp
		_ = json.Unmarshal(dec, &out)
		return out
	}

	r1 := callPreview("/")
	bodyBytes, _ := base64.StdEncoding.DecodeString(r1.BodyBase64)
	if r1.Status != 200 || string(bodyBytes) != "<h1>MeshDesk Preview OK</h1>" {
		t.Fatalf("unexpected preview html: status=%d body=%q", r1.Status, string(bodyBytes))
	}

	r2 := callPreview("/redirect")
	if r2.Status != 302 || r2.Headers["Location"] != "/target?ok=1" {
		t.Fatalf("expected relative redirect rewrite, got status=%d loc=%q", r2.Status, r2.Headers["Location"])
	}
}
