package provider

import (
	"strings"
	"testing"
)

func TestParseGeminiStreamLines(t *testing.T) {
	lines := []string{
		`{"type":"init","session_id":"gem-sess-123","model":"gemini-2.5-pro"}`,
		`{"type":"message","role":"user","content":"check repo"}`,
		`{"type":"tool_use","tool_name":"run_shell_command"}`,
		`{"type":"message","role":"assistant","content":"All ","delta":true}`,
		`{"type":"message","role":"assistant","content":"tests pass.","delta":true}`,
		`{"type":"result","status":"success"}`,
	}
	var (
		remoteID  string
		fullText  strings.Builder
		resultErr string
		events    []StreamEvent
	)
	for _, ln := range lines {
		parseGeminiStreamLine(ln, &remoteID, &fullText, &resultErr, func(e StreamEvent) {
			events = append(events, e)
		})
	}
	if remoteID != "gem-sess-123" {
		t.Fatalf("expected session_id gem-sess-123, got %q", remoteID)
	}
	if fullText.String() != "All tests pass." {
		t.Fatalf("unexpected text: %q", fullText.String())
	}
	if resultErr != "" {
		t.Fatalf("unexpected error: %q", resultErr)
	}
	var sawTool, sawSession bool
	for _, e := range events {
		if e.Type == "tool" && e.ToolName == "run_shell_command" {
			sawTool = true
		}
		if e.Type == "session" && e.RemoteSessionID == "gem-sess-123" {
			sawSession = true
		}
	}
	if !sawTool || !sawSession {
		t.Fatalf("expected tool and session events, got %+v", events)
	}
}

func TestParseDshStreamLines(t *testing.T) {
	lines := []string{
		`{"type":"session_started","session_id":"session-abc-999"}`,
		`{"type":"reasoning_delta","delta":"thinking"}`,
		`{"type":"tool_call","tool_name":"bash","command":"go test ./..."}`,
		`{"type":"text_delta","delta":"Done "}`,
		`{"type":"text_delta","delta":"fixed."}`,
		`{"type":"completed","content":"Done fixed."}`,
	}
	var (
		remoteID      string
		fullText      strings.Builder
		streamedDelta bool
		resultErr     string
		events        []StreamEvent
	)
	for _, ln := range lines {
		parseDshStreamLine(ln, &remoteID, &fullText, &streamedDelta, &resultErr, func(e StreamEvent) {
			events = append(events, e)
		})
	}
	if remoteID != "session-abc-999" {
		t.Fatalf("expected session-abc-999, got %q", remoteID)
	}
	if fullText.String() != "Done fixed." {
		t.Fatalf("unexpected text (must not duplicate on completed): %q", fullText.String())
	}
	if resultErr != "" {
		t.Fatalf("unexpected error: %q", resultErr)
	}
}
