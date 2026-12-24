package security

import (
	"errors"
	"math"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"
)

type ReplayGuard struct {
	mu   sync.Mutex
	seen map[string]time.Time
}

func NewReplayGuard() *ReplayGuard {
	return &ReplayGuard{seen: make(map[string]time.Time)}
}

func (g *ReplayGuard) Check(tsHeader, nonce string) error {
	ms, err := strconv.ParseInt(strings.TrimSpace(tsHeader), 10, 64)
	if err != nil {
		return errors.New("invalid timestamp")
	}
	diff := math.Abs(float64(time.Now().UnixMilli() - ms))
	if diff > 60_000 {
		return errors.New("request timestamp expired")
	}
	if len(nonce) < 8 {
		return errors.New("invalid nonce")
	}
	g.mu.Lock()
	defer g.mu.Unlock()
	now := time.Now()
	for k, exp := range g.seen {
		if now.After(exp) {
			delete(g.seen, k)
		}
	}
	if _, exists := g.seen[nonce]; exists {
		return errors.New("replayed nonce")
	}
	g.seen[nonce] = now.Add(90 * time.Second)
	return nil
}

type failBucket struct {
	count     int
	lastFail  time.Time
	blockedTo time.Time
}

type RateLimiter struct {
	mu      sync.Mutex
	buckets map[string]*failBucket
}

func NewRateLimiter() *RateLimiter {
	return &RateLimiter{buckets: make(map[string]*failBucket)}
}

func (l *RateLimiter) IsBlocked(ip string) bool {
	l.mu.Lock()
	defer l.mu.Unlock()
	b, ok := l.buckets[ip]
	if !ok {
		return false
	}
	now := time.Now()
	if b.count >= 5 {
		if now.After(b.blockedTo) {
			delete(l.buckets, ip)
			return false
		}
		return true
	}
	if !b.lastFail.IsZero() && now.Sub(b.lastFail) > 15*time.Minute {
		delete(l.buckets, ip)
	}
	return false
}

func (l *RateLimiter) RecordFailure(ip string) {
	l.mu.Lock()
	defer l.mu.Unlock()
	now := time.Now()
	b, ok := l.buckets[ip]
	if !ok || (!b.lastFail.IsZero() && now.Sub(b.lastFail) > 15*time.Minute && b.count < 5) {
		b = &failBucket{}
		l.buckets[ip] = b
	}
	b.count++
	b.lastFail = now
	if b.count >= 5 {
		b.blockedTo = now.Add(5 * time.Minute)
	}
}

func (l *RateLimiter) Reset(ip string) {
	l.mu.Lock()
	defer l.mu.Unlock()
	delete(l.buckets, ip)
}

// ValidateWorkdir ensures requested path resolves inside one of allowedDirs.
func ValidateWorkdir(requested string, allowedDirs []string) (string, error) {
	if len(allowedDirs) == 0 {
		return "", errors.New("no allowed workspace directory configured")
	}
	target := strings.TrimSpace(requested)
	if target == "" {
		target = allowedDirs[0]
	}
	absTarget, err := canonicalPath(target)
	if err != nil {
		return "", errors.New("invalid workdir path")
	}
	for _, root := range allowedDirs {
		absRoot, err := canonicalPath(root)
		if err != nil {
			continue
		}
		rel, err := filepath.Rel(absRoot, absTarget)
		if err == nil && rel != ".." && !strings.HasPrefix(rel, ".."+string(os.PathSeparator)) {
			return absTarget, nil
		}
	}
	return "", errors.New("workdir is outside allowed whitelist")
}

// CanonicalPath uses the same path resolution as ValidateWorkdir.
func CanonicalPath(p string) (string, error) { return canonicalPath(p) }

func canonicalPath(p string) (string, error) {
	abs, err := filepath.Abs(p)
	if err != nil {
		return "", err
	}
	abs = filepath.Clean(abs)
	if resolved, err := filepath.EvalSymlinks(abs); err == nil {
		return filepath.Clean(resolved), nil
	}
	// Target does not exist yet: resolve the deepest existing ancestor so a
	// symlinked parent directory cannot escape the workspace whitelist (SEC-07).
	var tail []string
	cur := abs
	for {
		parent := filepath.Dir(cur)
		if parent == cur {
			return abs, nil
		}
		tail = append(tail, filepath.Base(cur))
		cur = parent
		if resolved, err := filepath.EvalSymlinks(cur); err == nil {
			out := filepath.Clean(resolved)
			for i := len(tail) - 1; i >= 0; i-- {
				out = filepath.Join(out, tail[i])
			}
			return filepath.Clean(out), nil
		}
	}
}
