package provider

import (
	"os"
	"path/filepath"
	"strings"
	"time"
)

type codexLoadedThread struct {
	scope     codexThreadScope
	lastUsed  time.Time
	filePath  string
	diskMtime time.Time
	diskSize  int64
}

func defaultCodexSessionsDir() string {
	home, err := os.UserHomeDir()
	if err != nil || home == "" {
		return ""
	}
	return filepath.Join(home, ".codex", "sessions")
}

func findCodexSessionFile(root, threadID string) string {
	tid := strings.TrimSpace(threadID)
	if root == "" || tid == "" {
		return ""
	}
	var found string
	var compressed string
	var walk func(dir string, depth int)
	walk = func(dir string, depth int) {
		if found != "" || depth > 4 {
			return
		}
		entries, err := os.ReadDir(dir)
		if err != nil {
			return
		}
		for _, e := range entries {
			if found != "" {
				return
			}
			full := filepath.Join(dir, e.Name())
			if e.IsDir() || (e.Type()&os.ModeSymlink != 0) {
				if fi, err := os.Stat(full); err == nil && fi.IsDir() {
					walk(full, depth+1)
					continue
				}
			}
			name := e.Name()
			if strings.HasSuffix(name, ".jsonl.zst") && strings.Contains(name, tid) {
				compressed = full
			}
			if strings.HasSuffix(name, ".jsonl") && strings.Contains(name, tid) {
				found = full
				return
			}
		}
	}
	walk(root, 0)
	if found == "" {
		return compressed
	}
	return found
}

func probeCodexSessionDisk(root, threadID, knownPath string) (string, time.Time, int64) {
	p := strings.TrimSpace(knownPath)
	if live, ok := strings.CutSuffix(p, ".zst"); ok {
		if fi, err := os.Stat(live); err == nil && fi.Size() > 0 {
			return live, fi.ModTime(), fi.Size()
		}
	}
	if p != "" {
		if fi, err := os.Stat(p); err == nil {
			return p, fi.ModTime(), fi.Size()
		}
	}
	p = findCodexSessionFile(root, threadID)
	if p == "" {
		return "", time.Time{}, 0
	}
	if fi, err := os.Stat(p); err == nil {
		return p, fi.ModTime(), fi.Size()
	}
	return "", time.Time{}, 0
}

func isCodexThreadStale(root, threadID string, st *codexLoadedThread) bool {
	if st == nil || st.diskMtime.IsZero() {
		return false
	}
	// Ignore our own async post-turn jsonl flush right after a mobile turn.
	if time.Since(st.lastUsed) < 4*time.Second {
		return false
	}
	path, mtime, size := probeCodexSessionDisk(root, threadID, st.filePath)
	if mtime.IsZero() {
		return false
	}
	return path != st.filePath || mtime.After(st.diskMtime) || size != st.diskSize
}
