package server

import (
	"context"
	"runtime"
	"strings"
	"testing"
	"time"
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

func TestBuildShellCommandCancelKillsProcessTree(t *testing.T) {
	dir := t.TempDir()
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	// Spawn a nested child sleep process to ensure process-tree termination works.
	script := "sleep 30"
	if runtime.GOOS == "windows" {
		script = "cmd /c ping -n 30 127.0.0.1 >nul"
	}
	cmd := buildShellCommand(ctx, script, dir)
	if err := cmd.Start(); err != nil {
		t.Fatalf("failed to start shell command: %v", err)
	}
	time.AfterFunc(400*time.Millisecond, cancel)

	start := time.Now()
	_ = cmd.Wait()
	elapsed := time.Since(start)
	if elapsed > 6*time.Second {
		t.Fatalf("expected process tree to terminate promptly after cancel, took %v", elapsed)
	}
}
