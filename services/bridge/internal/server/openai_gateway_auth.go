package server

import (
	"crypto/rand"
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

// SetGatewayDataDir initializes the persistent local OpenRouter API key
// (~/.meshdesk/gateway_key.txt) and sessionKey mapping store.
func (s *Server) SetGatewayDataDir(dataDir string) {
	if strings.TrimSpace(dataDir) == "" {
		return
	}
	_ = os.MkdirAll(dataDir, 0o700)
	keyPath := filepath.Join(dataDir, "gateway_key.txt")
	key := ""
	if raw, err := os.ReadFile(keyPath); err == nil {
		key = strings.TrimSpace(string(raw))
	}
	if key == "" {
		var buf [16]byte
		_, _ = rand.Read(buf[:])
		key = "md-local-" + hex.EncodeToString(buf[:])
		_ = os.WriteFile(keyPath, []byte(key+"\n"), 0o600)
	}
	sessPath := filepath.Join(dataDir, "gateway_sessions.json")
	loaded := make(map[string]gatewaySessionEntry)
	if raw, err := os.ReadFile(sessPath); err == nil {
		_ = json.Unmarshal(raw, &loaded)
	}
	s.mu.Lock()
	s.gwKey = key
	s.gwSessPath = sessPath
	s.gwSessions = loaded
	if s.gwLocks == nil {
		s.gwLocks = make(map[string]*sync.Mutex)
	}
	s.mu.Unlock()
	s.initSyncAndCaches(dataDir)
}

func (s *Server) getGatewayKey() string {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return s.gwKey
}

func isAllowedLocalOrigin(origin string) bool {
	if origin == "" {
		return false
	}
	u, err := url.Parse(origin)
	if err != nil {
		return false
	}
	if u.Scheme == "wails" || u.Scheme == "app" {
		return true
	}
	if u.Scheme != "http" && u.Scheme != "https" {
		return false
	}
	h := strings.ToLower(u.Hostname())
	return h == "127.0.0.1" || h == "localhost" || h == "::1" || h == "wails.localhost"
}

func writeGatewayCORS(w http.ResponseWriter, r *http.Request) {
	origin := strings.TrimSpace(r.Header.Get("Origin"))
	if isAllowedLocalOrigin(origin) {
		w.Header().Set("Access-Control-Allow-Origin", origin)
		w.Header().Set("Vary", "Origin")
	}
	w.Header().Set("Access-Control-Allow-Headers", "Content-Type, Authorization, X-API-Key, X-MeshDesk-Session-Key, X-MeshDesk-Mode, X-MeshDesk-Workdir")
	w.Header().Set("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
}

func (s *Server) checkGatewayAuth(w http.ResponseWriter, r *http.Request) bool {
	expected := s.getGatewayKey()
	if expected == "" {
		return true
	}
	got := strings.TrimSpace(r.Header.Get("X-API-Key"))
	if got == "" {
		auth := strings.TrimSpace(r.Header.Get("Authorization"))
		if strings.HasPrefix(strings.ToLower(auth), "bearer ") {
			got = strings.TrimSpace(auth[7:])
		}
	}
	if subtle.ConstantTimeCompare([]byte(got), []byte(expected)) == 1 {
		return true
	}
	writePlainJSON(w, http.StatusUnauthorized, map[string]any{
		"error": map[string]any{
			"message": "Invalid or missing local MeshDesk gateway API key (Authorization: Bearer <key>)",
			"type":    "authentication_error",
		},
	})
	return false
}

func (s *Server) lockGatewaySession(sessionKey string) func() {
	if sessionKey == "" {
		return func() {}
	}
	s.mu.Lock()
	if s.gwLocks == nil {
		s.gwLocks = make(map[string]*sync.Mutex)
	}
	mu := s.gwLocks[sessionKey]
	if mu == nil {
		mu = &sync.Mutex{}
		s.gwLocks[sessionKey] = mu
	}
	s.mu.Unlock()
	mu.Lock()
	return mu.Unlock
}

func (s *Server) persistGatewaySessionsLocked() {
	if s.gwSessPath == "" {
		return
	}
	// Cap persisted session keys to the 200 most recently used.
	for len(s.gwSessions) > 200 {
		var oldestKey string
		var oldestTime time.Time
		for k, v := range s.gwSessions {
			if oldestKey == "" || v.UpdatedAt.Before(oldestTime) {
				oldestKey = k
				oldestTime = v.UpdatedAt
			}
		}
		if oldestKey == "" {
			break
		}
		delete(s.gwSessions, oldestKey)
		delete(s.gwLocks, oldestKey)
	}
	if raw, err := json.MarshalIndent(s.gwSessions, "", "  "); err == nil {
		tmp := s.gwSessPath + ".tmp"
		if os.WriteFile(tmp, raw, 0o600) == nil {
			if os.Rename(tmp, s.gwSessPath) != nil {
				_ = os.Remove(tmp)
				_ = os.WriteFile(s.gwSessPath, raw, 0o600)
			}
		}
	}
}
