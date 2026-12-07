package main

import (
	"os"
	"strings"
	"sync"
	"time"
)

// RevocationList hot-reloads a line-delimited UID deny list without restarting the relay.
type RevocationList struct {
	mu        sync.RWMutex
	path      string
	lastStat  time.Time
	lastMtime time.Time
	uids      map[string]struct{}
}

func NewRevocationList(path string) *RevocationList {
	r := &RevocationList{
		path: strings.TrimSpace(path),
		uids: make(map[string]struct{}),
	}
	r.reload(true)
	return r
}

func (r *RevocationList) IsRevoked(uid string) bool {
	if r == nil || r.path == "" {
		return false
	}
	key := strings.ToLower(strings.TrimSpace(uid))
	if key == "" {
		return false
	}
	r.reload(false)
	r.mu.RLock()
	_, ok := r.uids[key]
	r.mu.RUnlock()
	return ok
}

func (r *RevocationList) reload(force bool) {
	if r.path == "" {
		return
	}
	now := time.Now()
	r.mu.RLock()
	skip := !force && now.Sub(r.lastStat) < 2*time.Second
	prevMtime := r.lastMtime
	r.mu.RUnlock()
	if skip {
		return
	}
	info, err := os.Stat(r.path)
	if err != nil {
		r.mu.Lock()
		r.lastStat = now
		if os.IsNotExist(err) {
			r.uids = make(map[string]struct{})
			r.lastMtime = time.Time{}
		}
		r.mu.Unlock()
		return
	}
	if !force && info.ModTime().Equal(prevMtime) {
		r.mu.Lock()
		r.lastStat = now
		r.mu.Unlock()
		return
	}
	raw, err := os.ReadFile(r.path)
	if err != nil {
		return
	}
	next := make(map[string]struct{})
	for _, line := range strings.Split(string(raw), "\n") {
		line = strings.TrimSpace(line)
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		if idx := strings.IndexByte(line, '#'); idx >= 0 {
			line = strings.TrimSpace(line[:idx])
		}
		if line != "" {
			next[strings.ToLower(line)] = struct{}{}
		}
	}
	r.mu.Lock()
	r.uids = next
	r.lastMtime = info.ModTime()
	r.lastStat = now
	r.mu.Unlock()
}
