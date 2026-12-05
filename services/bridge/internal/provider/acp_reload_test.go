package provider

import (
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
}
