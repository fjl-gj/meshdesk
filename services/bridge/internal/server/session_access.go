package server

import (
	"encoding/json"
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strings"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/discovery"
)

// Only directories observed in a fresh local catalog may be used implicitly.
// Do not bootstrap authority from the disk cache or from request parameters.
func catalogDirs(rows []discovery.SessionSummary) map[string]string {
	dirs := make(map[string]string)
	home, _ := os.UserHomeDir()
	home = canonicalDir(home)
	for _, row := range rows {
		d := row.Workdir
		key := pathKey(d)
		if row.ID == "" || row.ProviderID == "" || !filepath.IsAbs(d) || filepath.Dir(d) == d ||
			strings.HasPrefix(filepath.ToSlash(d), "//") || key == pathKey(home) || dirs[key] != "" {
			continue
		}
		if fi, err := os.Stat(d); err == nil && fi.IsDir() {
			dirs[key] = d
		}
	}
	return dirs
}

// Keep the session picker separate from explicitly authorized roots.
// A project covered by a manual rule must never be promoted by the picker.
func (s *Server) autoSessionDirs() []string {
	p := s.policy()
	dirs := []string{}
	for _, dir := range p.discovered {
		if _, a := p.resolve(dir); a < chat {
			continue
		}
		if !p.hasRoot(dir) {
			dirs = append(dirs, dir)
		}
	}
	sort.Strings(dirs)
	return dirs
}

func (p accessPolicy) hasRoot(dir string) bool {
	for d := pathKey(dir); ; d = filepath.Dir(d) {
		if _, ok := p.roots[d]; ok {
			return true
		}
		if filepath.Dir(d) == d {
			return false
		}
	}
}

// Only return a generic reason. Never include a locked path or its original title.
func (p accessPolicy) lockedReason(dir string) string {
	if p.auto < chat {
		return ""
	}
	if strings.TrimSpace(dir) == "" || !filepath.IsAbs(dir) {
		return "会话缺少项目目录，请在原项目中打开会话"
	}
	if filepath.Dir(dir) == dir || strings.HasPrefix(filepath.ToSlash(dir), "//") {
		return "根目录或网络目录不能自动授权"
	}
	if home, err := os.UserHomeDir(); err == nil && pathKey(dir) == pathKey(canonicalDir(home)) {
		return "主目录不能自动授权，请使用具体项目目录"
	}
	if fi, err := os.Stat(dir); err != nil || !fi.IsDir() {
		return "项目目录不可用，请检查目录是否已移动"
	}
	return ""
}

type sessionAccessConfig struct {
	Mode     string          `json:"mode"`
	Excluded map[string]bool `json:"excluded,omitempty"`
}

func (s *Server) loadSessionAccessLocked() {
	if s.accessPath == "" {
		return
	}
	raw, err := os.ReadFile(filepath.Join(filepath.Dir(s.accessPath), "session_access.json"))
	var cfg sessionAccessConfig
	if err == nil && json.Unmarshal(raw, &cfg) == nil && (cfg.Mode == "chat" || cfg.Mode == "control" || cfg.Mode == "manual") {
		s.sessionAccess = cfg
	}
}

func (s *Server) sessionAccessMode() string {
	s.mu.RLock()
	defer s.mu.RUnlock()
	if s.accessFailed || s.sessionAccess.Mode == "" {
		return "manual"
	}
	return s.sessionAccess.Mode
}

// Only the first launch of a new installation opts into read-only chat.
// An upgrade, damaged policy or explicit manual scope must not broaden access.
func (s *Server) InitializeSessionDefaults() error {
	s.policyMu.Lock()
	defer s.policyMu.Unlock()
	s.mu.RLock()
	configured := s.sessionAccess.Mode != "" || s.accessFailed || len(s.accessRules) > 0 || s.accessPath == ""
	s.mu.RUnlock()
	if configured {
		return nil
	}
	return s.saveSessionAccess(sessionAccessConfig{Mode: "chat"})
}

// Called with policyMu held. Publish an immutable config only after durable
// replacement. Manual roots and per-project restrictions are kept separately.
func (s *Server) saveSessionAccess(cfg sessionAccessConfig) error {
	s.mu.RLock()
	path, broken := s.accessPath, s.accessFailed
	s.mu.RUnlock()
	if cfg.Mode == "" {
		cfg.Mode = "manual"
	}
	if broken && cfg.Mode != "manual" {
		return errors.New("项目权限配置损坏，请先恢复")
	}
	if path != "" {
		path = filepath.Join(filepath.Dir(path), "session_access.json")
		raw, err := json.Marshal(cfg)
		if err != nil {
			return err
		}
		tmp := path + ".tmp"
		if err = os.WriteFile(tmp, raw, 0600); err != nil {
			return err
		}
		if err = os.Rename(tmp, path); err != nil {
			_ = os.Remove(tmp)
			return err
		}
	}
	s.mu.Lock()
	s.sessionAccess = cfg
	s.mu.Unlock()
	return nil
}

func (s *Server) setSessionAccess(mode string) error {
	if mode != "manual" && mode != "chat" && mode != "control" {
		return errors.New("无效的会话权限")
	}
	s.policyMu.Lock()
	defer s.policyMu.Unlock()
	s.mu.RLock()
	cfg := s.sessionAccess
	s.mu.RUnlock()
	cfg.Mode = mode
	if err := s.saveSessionAccess(cfg); err != nil {
		return err
	}
	s.accessChanged()
	return nil
}

func (s *Server) handleSessionAccess(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Mode string `json:"mode"`
	}
	if json.NewDecoder(r.Body).Decode(&body) != nil || s.setSessionAccess(body.Mode) != nil {
		writePlainJSON(w, 400, map[string]string{"error": "无法保存会话权限"})
		return
	}
	writePlainJSON(w, 200, map[string]string{"mode": s.sessionAccessMode()})
}

// Terminal, external API and worktree requests still require a manual root.
func (s *Server) explicitDir(dir string, need accessLevel) (string, error) {
	p := s.policy()
	p.discovered = nil
	path, level := p.resolve(dir)
	if level < need {
		return "", accessError(level)
	}
	return path, nil
}
