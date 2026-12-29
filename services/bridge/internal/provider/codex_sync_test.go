package provider

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"testing"
	"time"
)

func TestNativeCodexCancelOnLoadedThreadReleasesOwner(t *testing.T) {
	dir := t.TempDir()
	c := &codexAppServerClient{
		loaded:      map[string]*codexLoadedThread{"existing": {scope: newCodexThreadScope(dir, "readonly"), lastUsed: time.Now()}},
		activeTurns: make(map[string]int),
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	_, err := c.runTurn(ctx, TurnRequest{RemoteSessionID: "existing", Workdir: dir, PermissionMode: "readonly"}, func(StreamEvent) {})
	if !errors.Is(err, context.Canceled) {
		t.Fatal(err)
	}
	if _, busy := c.nativeTurns.Load("existing"); busy || c.turnUsers != 0 || len(c.activeTurns) != 0 || len(c.loaded) != 0 {
		t.Fatal("cancelled thread retained ownership or scope")
	}
}

func TestNativeCodexThreadScopeAndStartup(t *testing.T) {
	dir := t.TempDir()
	for _, test := range []struct{ from, to, workdir string }{
		{"readonly", "full_access", dir}, {"full_access", "readonly", dir}, {"full_access", "auto_edits", dir}, {"readonly", "readonly", t.TempDir()},
	} {
		c := &codexAppServerClient{
			loaded:      map[string]*codexLoadedThread{"busy": {scope: newCodexThreadScope(dir, test.from), lastUsed: time.Now()}},
			activeTurns: map[string]int{"busy": 1},
		}
		if id, err := c.ensureThread(context.Background(), c.cmd, "busy", test.workdir, "", test.to, func(StreamEvent) {}); err == nil || id != "" {
			t.Error("cached thread reused across scopes")
		}
	}
	c := &codexAppServerClient{cmd: &exec.Cmd{}, turnUsers: 1}
	c.releaseIfIdle()
	if c.cmd == nil {
		t.Fatal("another turn shut down the starting app server")
	}
	c.turnUsers = 0
	c.releaseIfIdle()
	if c.cmd != nil {
		t.Fatal("idle app server was retained")
	}
}

func TestCodexCompressedThreadResumed(t *testing.T) {
	root := t.TempDir()
	path := filepath.Join(root, "rollout-thread.jsonl")
	if err := os.WriteFile(path+".zst", []byte("compressed"), 0o600); err != nil {
		t.Fatal(err)
	}
	p, mtime, size := probeCodexSessionDisk(root, "thread", "")
	if p != path+".zst" || mtime.IsZero() {
		t.Fatal("compressed thread was not found")
	}
	st := &codexLoadedThread{lastUsed: time.Now().Add(-time.Minute), filePath: p, diskMtime: mtime, diskSize: size}
	if err := os.WriteFile(path, []byte("live"), 0o600); err != nil {
		t.Fatal(err)
	}
	if !isCodexThreadStale(root, "thread", st) || findCodexSessionFile(root, "thread") != path {
		t.Fatal("expected live thread after resume")
	}
}

func TestCodexThreadDiskStaleDetection(t *testing.T) {
	root := t.TempDir()
	dayDir := filepath.Join(root, "2026", "12", "07")
	if err := os.MkdirAll(dayDir, 0o755); err != nil {
		t.Fatal(err)
	}
	tid := "019d5abc-1234-7890-abcd-ef0123456789"
	fp := filepath.Join(dayDir, "rollout-2026-12-07-"+tid+".jsonl")
	if err := os.WriteFile(fp, []byte("{\"type\":\"turn\"}\n"), 0o600); err != nil {
		t.Fatal(err)
	}

	gotPath, mtime, size := probeCodexSessionDisk(root, tid, "")
	if gotPath != fp || mtime.IsZero() || size == 0 {
		t.Fatalf("probe failed: path=%q mtime=%v size=%d", gotPath, mtime, size)
	}

	st := &codexLoadedThread{
		lastUsed:  time.Now().Add(-10 * time.Second),
		filePath:  gotPath,
		diskMtime: mtime,
		diskSize:  size,
	}
	if isCodexThreadStale(root, tid, st) {
		t.Fatalf("expected fresh thread before external write")
	}

	// Simulate desktop Codex appending a new turn to the .jsonl file
	if err := os.WriteFile(fp, []byte("{\"type\":\"turn\"}\n{\"type\":\"desktop_turn\"}\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	future := mtime.Add(5 * time.Second)
	_ = os.Chtimes(fp, future, future)

	if !isCodexThreadStale(root, tid, st) {
		t.Fatalf("expected stale thread after desktop external write")
	}
}

func TestCodexReleaseThreadAfterTurnRespectsConcurrentTurns(t *testing.T) {
	c := &codexAppServerClient{
		loaded: map[string]*codexLoadedThread{
			"t1": {lastUsed: time.Now()},
			"t2": {lastUsed: time.Now()},
		},
		activeTurns: map[string]int{"t1": 1, "t2": 1},
		pending:     make(map[int64]chan codexRPCMsg),
		subs:        make(map[string]func(string, json.RawMessage)),
	}
	// Finishing t1 while t2 is still active must evict t1 only and preserve t2.
	c.releaseThreadAfterTurn(c.cmd, "t1")
	if _, ok := c.loaded["t1"]; ok {
		t.Fatalf("expected t1 to be evicted immediately after turn end")
	}
	if _, ok := c.loaded["t2"]; !ok || c.activeTurns["t2"] != 1 {
		t.Fatalf("expected concurrent t2 to remain active")
	}
	// Finishing t2 clears both activeTurns and loaded cleanly.
	c.releaseThreadAfterTurn(c.cmd, "t2")
	if len(c.loaded) != 0 || len(c.activeTurns) != 0 {
		t.Fatalf("expected empty loaded/activeTurns after all turns finish, got loaded=%d active=%d", len(c.loaded), len(c.activeTurns))
	}
}
