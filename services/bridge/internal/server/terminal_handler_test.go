package server

import (
	"context"
	"strings"
	"testing"
)

func TestParseStandaloneCD(t *testing.T) {
	if target, ok := parseStandaloneCD("cd"); !ok || target != "" {
		t.Fatalf("expected bare cd, got %q %v", target, ok)
	}
	if target, ok := parseStandaloneCD(`cd "src/app"`); !ok || target != "src/app" {
		t.Fatalf("expected src/app, got %q %v", target, ok)
	}
	if _, ok := parseStandaloneCD("cd src && ls"); ok {
		t.Fatal("chained command should not match standalone cd")
	}
	if _, ok := parseStandaloneCD("echo hello"); ok {
		t.Fatal("echo should not match standalone cd")
	}
}

func TestBuildShellCommandRunsAndStreams(t *testing.T) {
	dir := t.TempDir()
	cmd := buildShellCommand(context.Background(), "echo meshdesk_shell_ok", dir)
	out, err := cmd.CombinedOutput()
	if err != nil {
		t.Fatalf("shell command failed: %v (%s)", err, string(out))
	}
	if !strings.Contains(string(out), "meshdesk_shell_ok") {
		t.Fatalf("unexpected output: %q", string(out))
	}
}

func TestTermRunCancelLifecycle(t *testing.T) {
	s := &Server{}
	cancelled := false
	s.registerTermRun("r1", func() { cancelled = true })
	if !s.cancelTermRun("r1") || !cancelled {
		t.Fatal("expected cancelTermRun to invoke cancel")
	}
	s.unregisterTermRun("r1")
	if s.cancelTermRun("r1") {
		t.Fatal("expected false after unregister")
	}
}
