package server

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
)

type fakeGatewayProvider struct {
	id       string
	lastReq  provider.TurnRequest
	turnSeq  int
}

func (f *fakeGatewayProvider) ID() string { return f.id }
func (f *fakeGatewayProvider) Info() provider.ProviderInfo {
	return provider.ProviderInfo{
		ID:        f.id,
		Name:      "Fake ACP",
		Available: true,
		Protocol:  "acp",
		Models:    []provider.ModelOption{{ID: "fast", Name: "Fast"}},
	}
}
func (f *fakeGatewayProvider) RunTurn(_ context.Context, req provider.TurnRequest, emit func(provider.StreamEvent)) (provider.TurnResult, error) {
	f.lastReq = req
	f.turnSeq++
	sid := req.RemoteSessionID
	if sid == "" {
		sid = "acp-sess-1"
		emit(provider.StreamEvent{Type: "session", RemoteSessionID: sid})
	}
	emit(provider.StreamEvent{Type: "thought", Text: "checking draft..."})
	emit(provider.StreamEvent{Type: "delta", Text: "Polished text."})
	return provider.TurnResult{AssistantText: "Polished text.", RemoteSessionID: sid}, nil
}

func TestOpenAIGatewaySessionKeyReadonlyAndStreaming(t *testing.T) {
	fake := &fakeGatewayProvider{id: "dsh"}
	dir := t.TempDir()
	s := New("test", []string{dir}, "0.11.0", nil, provider.NewRegistry(fake), nil)

	// 1) GET /local/v1/models
	reqM := httptest.NewRequest(http.MethodGet, "http://127.0.0.1:7890/local/v1/models", nil)
	reqM.RemoteAddr = "127.0.0.1:50000"
	recM := httptest.NewRecorder()
	s.handleLocalRequest(recM, reqM)
	if recM.Code != http.StatusOK || !strings.Contains(recM.Body.String(), `"dsh/fast"`) {
		t.Fatalf("unexpected models response (%d): %s", recM.Code, recM.Body.String())
	}

	// 2) First streaming turn with session_key + default readonly sandbox
	body1 := `{"model":"dsh/fast","stream":true,"session_key":"book1:chap2","messages":[{"role":"user","content":"润色这一段"}]}`
	req1 := httptest.NewRequest(http.MethodPost, "http://127.0.0.1:7890/local/v1/chat/completions", bytes.NewBufferString(body1))
	req1.RemoteAddr = "127.0.0.1:50001"
	rec1 := httptest.NewRecorder()
	s.handleLocalRequest(rec1, req1)
	if rec1.Code != http.StatusOK {
		t.Fatalf("stream failed (%d): %s", rec1.Code, rec1.Body.String())
	}
	out1 := rec1.Body.String()
	if !strings.Contains(out1, `"reasoning_content":"checking draft..."`) ||
		!strings.Contains(out1, `"content":"Polished text."`) ||
		!strings.Contains(out1, "data: [DONE]") {
		t.Fatalf("unexpected SSE output: %s", out1)
	}
	if fake.lastReq.PermissionMode != "readonly" || fake.lastReq.Model != "fast" {
		t.Fatalf("expected readonly mode and model fast, got %+v", fake.lastReq)
	}

	// 3) Second turn with same session_key should reuse acp-sess-1
	body2 := `{"model":"dsh/fast","stream":false,"session_key":"book1:chap2","messages":[{"role":"user","content":"再精简一点"}]}`
	req2 := httptest.NewRequest(http.MethodPost, "http://127.0.0.1:7890/local/v1/chat/completions", bytes.NewBufferString(body2))
	req2.RemoteAddr = "127.0.0.1:50002"
	rec2 := httptest.NewRecorder()
	s.handleLocalRequest(rec2, req2)
	if rec2.Code != http.StatusOK || fake.lastReq.RemoteSessionID != "acp-sess-1" {
		t.Fatalf("expected reused session acp-sess-1, got %q (%d)", fake.lastReq.RemoteSessionID, rec2.Code)
	}
	var resp2 map[string]any
	if err := json.Unmarshal(rec2.Body.Bytes(), &resp2); err != nil || resp2["meshdesk_session_id"] != "acp-sess-1" {
		t.Fatalf("unexpected non-stream JSON: %s", rec2.Body.String())
	}
}

func TestOpenAIGatewayAuthCORSAndPersistence(t *testing.T) {
	fake := &fakeGatewayProvider{id: "dsh"}
	dir := t.TempDir()
	dataDir := t.TempDir()
	s := New("test", []string{dir}, "0.11.1", nil, provider.NewRegistry(fake), nil)
	s.SetGatewayDataDir(dataDir)
	key := s.getGatewayKey()
	if !strings.HasPrefix(key, "md-local-") {
		t.Fatalf("expected generated md-local-* key, got %q", key)
	}

	// Missing auth -> 401/403 and evil origin must NOT receive ACAO
	reqNoAuth := httptest.NewRequest(http.MethodGet, "http://127.0.0.1:7890/local/v1/models", nil)
	reqNoAuth.RemoteAddr = "127.0.0.1:50010"
	reqNoAuth.Header.Set("Origin", "https://evil.example.com")
	recNoAuth := httptest.NewRecorder()
	s.handleLocalRequest(recNoAuth, reqNoAuth)
	if recNoAuth.Code != http.StatusUnauthorized && recNoAuth.Code != http.StatusForbidden {
		t.Fatalf("expected 401/403 without key, got %d", recNoAuth.Code)
	}
	if recNoAuth.Header().Get("Access-Control-Allow-Origin") != "" {
		t.Fatalf("evil origin must not be echoed in ACAO")
	}

	// Valid Bearer key + localhost origin -> 200 and sessionKey persisted across restart
	reqOk := httptest.NewRequest(http.MethodPost, "http://127.0.0.1:7890/local/v1/chat/completions",
		bytes.NewBufferString(`{"model":"dsh/fast","stream":false,"session_key":"book9:ch1","messages":[{"role":"user","content":"hi"}]}`))
	reqOk.RemoteAddr = "127.0.0.1:50011"
	reqOk.Header.Set("Origin", "http://localhost:3000")
	reqOk.Header.Set("Authorization", "Bearer "+key)
	recOk := httptest.NewRecorder()
	s.handleLocalRequest(recOk, reqOk)
	if recOk.Code != http.StatusOK || recOk.Header().Get("Access-Control-Allow-Origin") != "http://localhost:3000" {
		t.Fatalf("expected 200 + localhost ACAO, got %d (%q)", recOk.Code, recOk.Header().Get("Access-Control-Allow-Origin"))
	}

	// Simulate server restart and verify key + session_key mapping reload
	s2 := New("test", []string{dir}, "0.11.1", nil, provider.NewRegistry(fake), nil)
	s2.SetGatewayDataDir(dataDir)
	if s2.getGatewayKey() != key {
		t.Fatalf("expected persisted key %q, got %q", key, s2.getGatewayKey())
	}
	s2.mu.RLock()
	persisted := s2.gwSessions["book9:ch1"]
	s2.mu.RUnlock()
	if persisted.RemoteSessionID != "acp-sess-1" {
		t.Fatalf("expected persisted acp-sess-1 after restart, got %+v", persisted)
	}
}
