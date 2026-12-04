package main

import (
	"net"
	"testing"
)

func TestBindBridgeListenerFallbackOnLoopbackConflict(t *testing.T) {
	blocker, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("failed to bind blocker: %v", err)
	}
	defer blocker.Close()

	blockedPort := blocker.Addr().(*net.TCPAddr).Port
	ln, actualPort, notice, err := bindBridgeListener("0.0.0.0", blockedPort, false)
	if err != nil {
		t.Fatalf("expected auto-fallback listener, got error: %v", err)
	}
	defer ln.Close()

	if actualPort == blockedPort {
		t.Fatalf("expected fallback port different from blocked %d", blockedPort)
	}
	if notice == "" {
		t.Fatalf("expected non-empty conflict notice")
	}

	// Explicit port must fail instead of silently shifting.
	ln2, _, _, err2 := bindBridgeListener("0.0.0.0", blockedPort, true)
	if err2 == nil {
		ln2.Close()
		t.Fatalf("expected explicit blocked port %d to fail", blockedPort)
	}
}
