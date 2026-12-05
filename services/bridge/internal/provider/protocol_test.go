package provider

import (
	"encoding/json"
	"fmt"
	"strings"
	"sync"
	"testing"
)

func TestHandleACPUpdateStreamsTextAndTools(t *testing.T) {
	var (
		mu     sync.Mutex
		buf    strings.Builder
		events []StreamEvent
	)
	emit := func(e StreamEvent) { events = append(events, e) }

	handleACPUpdate(json.RawMessage(`{"update":{"sessionUpdate":"agent_thought_chunk"}}`), &mu, &buf, nil, nil, emit)
	handleACPUpdate(json.RawMessage(`{"update":{"sessionUpdate":"tool_call","kind":"bash","title":"go test"}}`), &mu, &buf, nil, nil, emit)
	handleACPUpdate(json.RawMessage(`{"update":{"sessionUpdate":"agent_message_chunk","content":{"text":"Hello "}}}`), &mu, &buf, nil, nil, emit)
	handleACPUpdate(json.RawMessage(`{"update":{"sessionUpdate":"agent_message_chunk","content":{"text":"World"}}}`), &mu, &buf, nil, nil, emit)

	if buf.String() != "Hello World" {
		t.Fatalf("unexpected text: %q", buf.String())
	}
	if len(events) != 4 || events[1].Type != "tool" || events[1].ToolName != "bash" {
		t.Fatalf("unexpected events: %+v", events)
	}
}

func TestExtractThreadID(t *testing.T) {
	if got := extractThreadID(json.RawMessage(`{"thread":{"id":"thr_nested"}}`)); got != "thr_nested" {
		t.Fatalf("expected nested thread id, got %q", got)
	}
	if got := extractThreadID(json.RawMessage(`{"threadId":"thr_flat"}`)); got != "thr_flat" {
		t.Fatalf("expected flat thread id, got %q", got)
	}
}

func TestShutdownAllSafeWhenIdle(t *testing.T) {
	ShutdownAll()
}

func TestReadJSONLinesHandlesOversizedLine(t *testing.T) {
	huge := `{"data":"` + strings.Repeat("a", 10*1024*1024) + `"}`
	var lines []string
	readJSONLines(strings.NewReader(huge+"\n{\"ok\":true}\n"), func(s string) {
		lines = append(lines, s)
	})
	if len(lines) != 2 || len(lines[0]) != len(huge) || lines[1] != `{"ok":true}` {
		t.Fatalf("unexpected lines count=%d len0=%d", len(lines), len(lines[0]))
	}
}

func TestParseACPConfigState(t *testing.T) {
	raw := json.RawMessage(`{"configOptions":[{"id":"model","currentValue":"gemini-4-neon"},{"id":"thought_level","currentValue":"high"}]}`)
	m, eff, _ := parseACPConfigState(raw)
	if m != "gemini-4-neon" || eff != "high" {
		t.Fatalf("got model=%q effort=%q", m, eff)
	}
}

func TestFormatCodexResumeErrActiveWriter(t *testing.T) {
	err := formatCodexResumeErr(fmt.Errorf("codex error (-32600): thread 123 already has an active writer"))
	if !strings.Contains(err.Error(), "Codex App") {
		t.Fatalf("expected user-friendly active-writer message, got: %v", err)
	}
}


func TestACPResumeFallbackAndTransportErrors(t *testing.T) {
	if !isACPMethodUnsupported(fmt.Errorf("acp error (-32601): Method not found")) {
		t.Fatalf("expected -32601 to trigger session/load fallback")
	}
	if isACPMethodUnsupported(fmt.Errorf("acp error (-32000): trajectory not found")) {
		t.Fatalf("did not expect trajectory error to trigger method fallback")
	}
	if !isACPTransportClosed(fmt.Errorf("acp connection closed")) {
		t.Fatalf("expected acp connection closed to trigger auto-restart")
	}
	if !isACPTransportClosed(fmt.Errorf("write |1: broken pipe")) {
		t.Fatalf("expected broken pipe to trigger auto-restart")
	}
}
