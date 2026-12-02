package provider

import (
	"encoding/json"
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

	handleACPUpdate(json.RawMessage(`{"update":{"sessionUpdate":"agent_thought_chunk"}}`), &mu, &buf, emit)
	handleACPUpdate(json.RawMessage(`{"update":{"sessionUpdate":"tool_call","kind":"bash","title":"go test"}}`), &mu, &buf, emit)
	handleACPUpdate(json.RawMessage(`{"update":{"sessionUpdate":"agent_message_chunk","content":{"text":"Hello "}}}`), &mu, &buf, emit)
	handleACPUpdate(json.RawMessage(`{"update":{"sessionUpdate":"agent_message_chunk","content":{"text":"World"}}}`), &mu, &buf, emit)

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
