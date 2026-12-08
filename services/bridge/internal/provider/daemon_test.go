package provider

import (
	"context"
	"runtime"
	"strings"
	"testing"
	"time"
)

func TestTailBufferBoundsOutput(t *testing.T) {
	tb := newTailBuffer(16)
	_, _ = tb.Write([]byte("0123456789"))
	_, _ = tb.Write([]byte("abcdefghij"))
	got := tb.String()
	if got != "456789abcdefghij" {
		t.Fatalf("unexpected tailBuffer content: %q", got)
	}
}

func TestACPClientEarlyExitDoesNotDeadlockAndSurfacesStderr(t *testing.T) {
	bin, args := "sh", []string{"-c", "echo boom-acp-err >&2; exit 1"}
	if runtime.GOOS == "windows" {
		bin, args = "cmd.exe", []string{"/c", "echo boom-acp-err 1>&2 & exit /b 1"}
	}
	c := &agyACPClient{
		providerID: "test-early-exit",
		bin:        bin,
		args:       args,
		pending:    make(map[int64]chan acpRPCMsg),
		subs:       make(map[string]func(acpRPCMsg)),
		loaded:     make(map[string]*agyLoadedSession),
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	start := time.Now()
	err := c.ensureStarted(ctx)
	elapsed := time.Since(start)
	if err == nil {
		t.Fatal("expected ensureStarted to fail on early exit")
	}
	if elapsed > 8*time.Second {
		t.Fatalf("ensureStarted deadlocked/timed out (%v): %v", elapsed, err)
	}
	if !strings.Contains(err.Error(), "boom-acp-err") {
		t.Fatalf("expected stderr to be surfaced in error, got: %v", err)
	}
}
