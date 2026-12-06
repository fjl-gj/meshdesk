package provider

import (
	"strings"
	"testing"
)

func TestParseWorkBuddyStreamEvents(t *testing.T) {
	st := &wbStreamState{}
	var deltas, thoughts, tools []string
	emit := func(ev StreamEvent) {
		switch ev.Type {
		case "delta":
			deltas = append(deltas, ev.Text)
		case "thought":
			thoughts = append(thoughts, ev.Text)
		case "tool":
			tools = append(tools, ev.ToolName)
		}
	}

	lines := []string{
		`{"type":"system","subtype":"init","session_id":"wb-sess-1"}`,
		`{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"inspecting code"}}}`,
		`{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"WB_OK"}}}`,
		`{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Read"},{"type":"text","text":"WB_OK"}]}}`,
		`{"type":"result","is_error":false,"result":"WB_OK"}`,
	}
	for _, l := range lines {
		parseWorkBuddyStreamLine(l, st, emit)
	}
	if st.remoteID != "wb-sess-1" {
		t.Fatalf("unexpected remoteID: %q", st.remoteID)
	}
	if st.fullText.String() != "WB_OK" || len(deltas) != 1 {
		t.Fatalf("expected deduplicated WB_OK delta, got text=%q deltas=%v", st.fullText.String(), deltas)
	}
	if len(thoughts) != 1 || thoughts[0] != "inspecting code" {
		t.Fatalf("unexpected thoughts: %v", thoughts)
	}
	if len(tools) != 1 || tools[0] != "Read" {
		t.Fatalf("unexpected tools: %v", tools)
	}
}

func TestParseWorkBuddyAuthError(t *testing.T) {
	st := &wbStreamState{}
	parseWorkBuddyStreamLine(
		`{"type":"result","is_error":true,"errors":["Authentication required. Please use /login command to sign in to your account"]}`,
		st,
		nil,
	)
	msg := formatWorkBuddyError(st.resultErr)
	if !strings.Contains(msg, "WorkBuddy CLI") || !strings.Contains(msg, "/login") {
		t.Fatalf("expected friendly Chinese login hint, got: %q", msg)
	}
}
