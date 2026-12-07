package main

import (
	"strings"
	"testing"
)

func TestDeriveDefaultNodeID(t *testing.T) {
	a := deriveDefaultNodeID("MacBook-Pro.local", "pubKeyAlpha123")
	b := deriveDefaultNodeID("MacBook-Pro.local", "pubKeyBeta456")
	if a == b {
		t.Fatalf("same hostname with different bridge keys must not collide: %q", a)
	}
	if a != deriveDefaultNodeID("MacBook-Pro.local", "pubKeyAlpha123") {
		t.Fatalf("node ID must be deterministic for the same key")
	}
	if !strings.HasPrefix(a, "macbook-pro-loca-") {
		t.Fatalf("unexpected prefix: %q", a)
	}

	nonASCII := deriveDefaultNodeID("张三的工作电脑", "pubKeyAlpha123")
	if !strings.HasPrefix(nonASCII, "node-") {
		t.Fatalf("non-ASCII hostname should fall back to node- prefix, got %q", nonASCII)
	}
	parts := strings.Split(nonASCII, "-")
	if len(parts) != 2 || len(parts[1]) != 16 {
		t.Fatalf("expected 16-char hex fingerprint, got %q", nonASCII)
	}
}
