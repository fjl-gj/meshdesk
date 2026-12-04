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
	reqM := httptest.NewRequest(http.MethodGet, "/local/v1/models", nil)
	reqM.RemoteAddr = "127.0.0.1:50000"
	recM := httptest.NewRecorder()
	s.handleLocalRequest(recM, reqM)
	if recM.Code != http.StatusOK || !strings.Contains(recM.Body.String(), `"dsh/fast"`) {
		t.Fatalf("unexpected models response (%d): %s", recM.Code, recM.Body.String())
	}

	// 2) First streaming turn with session_key + default readonly sandbox
	body1 := `{"model":"dsh/fast","stream":true,"session_key":"book1:chap2","messages":[{"role":"user","content":"润色这一段"}]}`
	req1 := httptest.NewRequest(http.MethodPost, "/local/v1/chat/completions", bytes.NewBufferString(body1))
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
	req2 := httptest.NewRequest(http.MethodPost, "/local/v1/chat/completions", bytes.NewBufferString(body2))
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
