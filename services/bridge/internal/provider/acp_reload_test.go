package provider

import (
	"strings"
	"sync"
	"testing"
	"time"
)

func TestACPSessionDiskStaleDetection(t *testing.T) {
	t0 := time.Date(2026, 12, 5, 19, 0, 0, 0, time.UTC)
	cur := t0
	c := &agyACPClient{
		providerID:  "antigravity",
		displayName: "Antigravity",
		diskMtimeFn: func(string) time.Time { return cur },
	}
	st := &agyLoadedSession{diskMtime: t0}
	if c.isSessionDiskStale("s1", st) {
		t.Fatal("expected fresh session when disk mtime unchanged")
	}
	cur = t0.Add(2 * time.Second)
	if !c.isSessionDiskStale("s1", st) {
		t.Fatal("expected stale session when native IDE wrote newer disk state")
	}
	if c.isSessionDiskStale("s1", &agyLoadedSession{}) {
		t.Fatal("expected zero baseline diskMtime not to trigger stale reload")
	}
	recent := &agyLoadedSession{diskMtime: t0, lastUsed: time.Now()}
	if c.isSessionDiskStale("s1", recent) {
		t.Fatal("expected post-turn cooldown to suppress self-flush stale reload")
	}
}

func TestHandleACPUpdateDeduplicatesTools(t *testing.T) {
	var (
		mu       sync.Mutex
		fullText strings.Builder
		seen     = make(map[string]struct{})
		last     string
		got      []StreamEvent
	)
	emit := func(e StreamEvent) { got = append(got, e) }
	handleACPUpdate([]byte(`{"update":{"sessionUpdate":"tool_call","toolCallId":"tc1","kind":"read","title":"File e:/a/b.go"}}`), &mu, &fullText, seen, &last, emit)
	handleACPUpdate([]byte(`{"update":{"sessionUpdate":"tool_call_update","toolCallId":"tc1","kind":"read","title":"File /e:/a/b.go"}}`), &mu, &fullText, seen, &last, emit)
	handleACPUpdate([]byte(`{"update":{"sessionUpdate":"tool_call","kind":"edit","title":"File e:/a/b.go"}}`), &mu, &fullText, seen, &last, emit)
	handleACPUpdate([]byte(`{"update":{"sessionUpdate":"tool_call_update","kind":"edit","title":"File /e:/a/b.go"}}`), &mu, &fullText, seen, &last, emit)
	if len(got) != 2 {
		t.Fatalf("expected 2 deduplicated tool events, got %d: %+v", len(got), got)
	}
}
