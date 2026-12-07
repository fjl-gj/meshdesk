package provider

import (
	"os"
	"path/filepath"
	"testing"
	"time"
)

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
