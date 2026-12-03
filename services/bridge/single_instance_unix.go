//go:build desktop && !windows

package main

import (
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"time"
)

var (
	unixLockMu   sync.Mutex
	unixLockFile *os.File
)

func hasSystemTray() bool      { return false }
func startSystemTray(_, _ func()) {}
func stopSystemTray()          {}

// acquireSingleInstance uses an advisory flock on ~/.meshdesk/desktop.lock.
// If another instance holds the lock, it wakes its window via loopback and returns false.
func acquireSingleInstance(addr string) bool {
	home, err := os.UserHomeDir()
	if err != nil {
		return true
	}
	dir := filepath.Join(home, ".meshdesk")
	_ = os.MkdirAll(dir, 0o700)
	lockPath := filepath.Join(dir, "desktop.lock")

	attempts := 1
	if os.Getenv("MESHDESK_RESTARTING") == "1" {
		attempts = 25
	}
	for i := 0; i < attempts; i++ {
		f, openErr := os.OpenFile(lockPath, os.O_CREATE|os.O_RDWR, 0o600)
		if openErr != nil {
			return true
		}
		if err := syscall.Flock(int(f.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
			_ = f.Close()
			if i+1 < attempts {
				time.Sleep(150 * time.Millisecond)
				continue
			}
			port := "7890"
			if idx := strings.LastIndex(addr, ":"); idx >= 0 && idx+1 < len(addr) {
				port = addr[idx+1:]
			}
			c := &http.Client{Timeout: 2 * time.Second}
			resp, reqErr := c.Post("http://127.0.0.1:"+port+"/local/window/show", "application/json", nil)
			if reqErr == nil {
				resp.Body.Close()
			}
			return false
		}
		unixLockMu.Lock()
		unixLockFile = f
		unixLockMu.Unlock()
		return true
	}
	return false
}

func releaseSingleInstance() {
	unixLockMu.Lock()
	f := unixLockFile
	unixLockFile = nil
	unixLockMu.Unlock()
	if f != nil {
		_ = syscall.Flock(int(f.Fd()), syscall.LOCK_UN)
		_ = f.Close()
	}
}
