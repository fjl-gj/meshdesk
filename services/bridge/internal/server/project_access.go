package server

import (
	"encoding/json"
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/discovery"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/security"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/store"
)

type accessLevel int

const (
	hidden accessLevel = iota
	locked
	view
	chat
	control
)

var labels = [...]string{"hidden", "locked", "view", "chat", "control"}

func (a accessLevel) String() string { return labels[a] }
func parseAccess(v string) accessLevel {
	for a, label := range labels {
		if label == v {
			return accessLevel(a)
		}
	}
	return locked
}

const noProject = "项目目录未授权，请在电脑端「设置 → 服务与目录 → 授权项目目录」添加该项目"

func accessError(a accessLevel) error {
	switch a {
	case hidden:
		return errors.New("会话不可用，请刷新列表")
	case view:
		return errors.New("该项目仅允许查看，无法发送或控制任务")
	case chat:
		return errors.New("该项目仅允许查看和对话，操作需要完全控制权限")
	}
	return errors.New(noProject)
}
func canonicalDir(dir string) string {
	if strings.TrimSpace(dir) == "" {
		return ""
	}
	if path, err := security.CanonicalPath(dir); err == nil {
		return path
	}
	return dir
}

func canonicalRows(rows []discovery.SessionSummary) {
	paths := map[string]string{}
	for i := range rows {
		dir := rows[i].Workdir
		v, ok := paths[dir]
		if !ok {
			v = canonicalDir(dir)
			paths[dir] = v
		}
		rows[i].Workdir = v
	}
}

func pathKey(path string) string {
	if path == "" {
		return ""
	}
	path = filepath.Clean(path)
	if runtime.GOOS == "windows" {
		return strings.ToLower(path)
	}
	return path
}

type accessPolicy struct {
	roots      map[string]accessLevel
	discovered map[string]string
	auto       accessLevel
	excluded   map[string]bool
	epoch      uint64
}

func (s *Server) policy() accessPolicy {
	s.mu.RLock()
	if (s.sessionDirs == nil || time.Since(s.sessionsAt) >= 3*time.Second) && s.store != nil && parseAccess(s.sessionAccess.Mode) >= chat && !s.accessFailed {
		s.mu.RUnlock()
		s.listSessionCatalog()
		s.mu.RLock()
	}
	cfg, discovered := s.sessionAccess, s.sessionDirs
	dirs := append([]string(nil), s.allowedDirs...)
	rules, failed, epoch := s.accessRules, s.accessFailed, s.policyEpoch
	s.mu.RUnlock()
	p := accessPolicy{roots: make(map[string]accessLevel), epoch: epoch}
	if !failed && (cfg.Mode == "chat" || cfg.Mode == "control") {
		p.auto, p.discovered, p.excluded = parseAccess(cfg.Mode), discovered, cfg.Excluded
	}
	for _, d := range dirs {
		root, err := security.CanonicalPath(d)
		if err != nil || strings.TrimSpace(d) == "" {
			continue
		}
		a := control
		if v, ok := rules[pathKey(d)]; ok {
			a = parseAccess(v)
		}
		if failed {
			a = hidden
		}
		key := pathKey(root)
		if prev, ok := p.roots[key]; !ok || a < prev {
			p.roots[key] = a
		}
	}
	return p
}
func (p accessPolicy) resolve(dir string) (string, accessLevel) {
	if strings.TrimSpace(dir) == "" {
		return "", locked
	}
	path, err := security.CanonicalPath(dir)
	if err != nil {
		return "", locked
	}
	key := pathKey(path)
	for root := key; ; {
		if level, ok := p.roots[root]; ok {
			return path, level
		}
		if p.excluded[root] {
			return path, locked
		}
		next := filepath.Dir(root)
		if next == root {
			break
		}
		root = next
	}
	if p.discovered[key] != "" && filepath.IsAbs(dir) && pathKey(dir) == key {
		if info, err := os.Stat(path); err == nil && info.IsDir() {
			return path, p.auto
		}
	}
	return path, locked
}
func (s *Server) projectDir(dir string, need accessLevel) (string, error) {
	path, a := s.policy().resolve(dir)
	if a < need {
		return "", accessError(a)
	}
	return path, nil
}
func (s *Server) newSessionDir(dir string, need accessLevel) (string, error) {
	if strings.TrimSpace(dir) == "" {
		if len(s.autoSessionDirs()) > 0 {
			return "", errors.New("请明确选择会话的项目目录")
		}
		return s.newProjectDir(dir, need)
	}
	return s.projectDir(dir, need)
}
func (s *Server) newProjectDir(dir string, need accessLevel) (string, error) {
	if strings.TrimSpace(dir) == "" {
		dirs := s.getAllowedDirs()
		if len(dirs) != 1 {
			return "", errors.New("请明确选择一个已授权项目目录")
		}
		dir = dirs[0]
	}
	return s.explicitDir(dir, need)
}
func (s *Server) loadAccessLocked(path string) {
	s.accessPath = path
	s.loadSessionAccessLocked()
	raw, err := os.ReadFile(path)
	if os.IsNotExist(err) {
		return
	}
	var rules map[string]string
	if err != nil || json.Unmarshal(raw, &rules) != nil || rules == nil {
		s.accessFailed = true
		return
	}
	s.accessRules = rules
}
func (s *Server) setAccess(dir, level string) error {
	if parseAccess(level) == locked {
		return errors.New("请选择有效权限")
	}
	s.policyMu.Lock()
	defer s.policyMu.Unlock()
	found := false
	for _, root := range s.getAllowedDirs() {
		if pathKey(root) == pathKey(dir) {
			found = true
			break
		}
	}
	if !found {
		return errors.New("授权目录已变化，请刷新设置")
	}
	s.mu.RLock()
	path, broken := s.accessPath, s.accessFailed
	rules := make(map[string]string, len(s.accessRules)+1)
	for k, v := range s.accessRules {
		rules[k] = v
	}
	s.mu.RUnlock()
	if broken {
		return errors.New("项目权限配置损坏，请先在电脑端恢复配置")
	}
	rules[pathKey(dir)] = level
	if path != "" {
		data, err := json.MarshalIndent(rules, "", "  ")
		if err != nil {
			return err
		}
		tmp := path + ".tmp"
		if err = os.WriteFile(tmp, data, 0600); err != nil {
			return err
		}
		if err = os.Rename(tmp, path); err != nil {
			os.Remove(tmp)
			return err
		}
	}
	s.mu.Lock()
	s.accessRules = rules
	s.mu.Unlock()
	s.accessChanged()
	return nil
}
func (s *Server) handleProjectAccess(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Dir    string `json:"dir"`
		Access string `json:"access"`
	}
	if json.NewDecoder(r.Body).Decode(&req) != nil || req.Dir == "" {
		writePlainJSON(w, 400, map[string]string{"error": "请选择项目"})
		return
	}
	if err := s.setAccess(req.Dir, req.Access); err != nil {
		writePlainJSON(w, 400, map[string]string{"error": err.Error()})
		return
	}
	writePlainJSON(w, 200, map[string]bool{"ok": true})
}
func (s *Server) accessByDir() map[string]string {
	levels := map[string]string{}
	p := s.policy()
	for _, dir := range s.getAllowedDirs() {
		_, level := p.resolve(dir)
		levels[dir] = level.String()
	}
	return levels
}

func (s *Server) accessChanged() {
	p := s.policy()
	s.mu.Lock()
	s.policyEpoch++
	s.tgBot.Revoke(func(dir string) bool { path, a := p.resolve(dir); return a >= view && pathKey(path) == pathKey(dir) })
	mgr := s.wxBot
	s.sessionsAt = time.Time{}
	terminalPolicy := p
	terminalPolicy.discovered = nil
	// The local gateway and terminals require explicit project grants.
	// A matching auto-discovered directory cannot keep these turns alive.
	for run := range s.gwTurns {
		if dir, a := terminalPolicy.resolve(run.dir); a < run.required || pathKey(dir) != pathKey(run.dir) {
			run.cancel()
		}
	}
	for id, dir := range s.termDirs {
		if _, a := terminalPolicy.resolve(dir); a < control {
			if cancel := s.termRuns[id]; cancel != nil {
				cancel()
			}
		}
	}
	active := make(map[*detachedRun]bool)
	for _, r := range s.runs {
		active[r] = true
	}
	for id, q := range s.queues {
		keep := q[:0]
		for _, item := range q {
			_, a := p.resolve(item.dir)
			if a == chat && item.ceiling == control {
				// A queued edit is no longer the task the user authorized.
				// Keep it as a non-executable draft, never replay it on upgrade.
				if s.interrupted == nil {
					s.interrupted = make(map[string][]QueuedTurn)
				}
				item.Interrupted = true
				item.tg, item.binding, item.notify = nil, nil, nil
				s.interrupted[id] = append(s.interrupted[id], item)
			} else if a >= chat {
				keep = append(keep, item)
			}
		}
		clear(q[len(keep):])
		if len(keep) == 0 {
			delete(s.queues, id)
		} else {
			s.queues[id] = keep
		}
	}
	s.saveQueueLocked()
	s.mu.Unlock()
	for r := range active {
		if _, a := p.resolve(r.dir); a < max(chat, r.required) && r.cancel != nil {
			s.revokeTurn(r)
		}
	}
	for _, item := range s.listPendingApprovals() {
		if !s.canApprove(item) {
			s.decideApproval(item.ID, false)
		}
	}
	s.emitHubEvent(HubEvent{Type: "project_access_changed"})
	// A WeChat decision can hold the router lock while waiting for policyMu.
	// Invalidate caches outside that lock order. Commands also recheck live access.
	if mgr != nil {
		go mgr.RefreshAccess(func(dir string) bool { _, a := p.resolve(dir); return a >= view })
	}
}

// A running control turn cannot downgrade its provider sandbox in place.
func (s *Server) createdSession(sess *store.Session) any {
	_, a := s.policy().resolve(sess.Workdir)
	return struct {
		*store.Session
		ProjectAccess string `json:"projectAccess"`
	}{sess, a.String()}
}

func (s *Server) sessionLevel(id string) accessLevel {
	if id == "" {
		return hidden
	}
	s.mu.RLock()
	run := s.runs[id]
	s.mu.RUnlock()
	if run != nil && run.id == id && run.dir != "" {
		if !s.runProjectCurrent(run) {
			return hidden
		}
		_, a := s.policy().resolve(run.dir)
		return a
	}
	if s.store == nil {
		return hidden
	}
	if d, ok := s.loadAnySession(id); ok {
		_, a := s.policy().resolve(d.Workdir)
		return a
	}
	return hidden
}
func (s *Server) visibleSessions(rows []discovery.SessionSummary) []discovery.SessionSummary {
	p := s.policy()
	dirs := map[string]accessLevel{}
	out := make([]discovery.SessionSummary, 0, len(rows))
	for _, row := range rows {
		a, ok := dirs[row.Workdir]
		if !ok {
			_, a = p.resolve(row.Workdir)
			dirs[row.Workdir] = a
		}
		if a == hidden {
			continue
		}
		if a == locked {
			// A locked placeholder lets the owner identify which project to authorize.
			title := p.lockedReason(row.Workdir)
			if title == "" {
				title = "需授权项目目录"
			}
			row = discovery.SessionSummary{ID: row.ID, ProjectName: row.ProjectName, ProviderID: row.ProviderID, Source: row.Source, OriginForm: row.OriginForm, Title: title}
		}
		row.ProjectAccess = a.String()
		if a < control {
			row.HasPendingApproval = false
		}
		out = append(out, row)
	}
	compactNativeRanks(out)
	return out
}

func neededAccess(method, action string) accessLevel {
	if (method == http.MethodGet && (action == "" || action == "stream")) || action == "artifact" {
		return view
	}
	if action == "messages" || action == "upload" || action == "cancel" || action == "queue/flush" || (action == "queue" && method == http.MethodDelete) {
		return chat
	}
	return control
}
func (s *Server) authorizeSession(w http.ResponseWriter, r *http.Request, id, action string, encrypted bool) bool {
	need := neededAccess(r.Method, action)
	sess, ok := s.loadAnySession(id)
	code := http.StatusNotFound
	msg := "会话不存在，请刷新列表"
	if ok {
		p := s.policy()
		_, a := p.resolve(sess.Workdir)
		if a >= need {
			return true
		}
		code = http.StatusForbidden
		msg = accessError(a).Error()
		if a == locked {
			if reason := p.lockedReason(sess.Workdir); reason != "" {
				msg = reason
			}
		}
	} else if s.ambiguousNative(id) {
		code, msg = http.StatusConflict, discovery.ErrAmbiguousAntigravitySession.Error()
	} else if action == "stream" && s.getRun(id, "") == nil {
		// Preserve the terminal idle event for an already deleted session.
		return true
	}
	data := map[string]string{"error": msg}
	if encrypted {
		writeEncryptedJSON(w, r, code, data)
	} else {
		writePlainJSON(w, code, data)
	}
	return false
}
func (s *Server) sessionEndpoint(action string, h http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if s.authorizeSession(w, r, r.PathValue("id"), action, true) {
			h(w, r)
		} else if action == "messages" {
			trace := deliveryLog(r)
			trace("received")
			trace("rejected")
		}
	}
}

func (s *Server) visibleDirs(need accessLevel) []string {
	p := s.policy()
	out := []string{}
	for _, dir := range s.getAllowedDirs() {
		if _, a := p.resolve(dir); a >= need {
			out = append(out, dir)
		}
	}
	return out
}

func (s *Server) runProjectCurrent(run *detachedRun) bool {
	if run.provider != "antigravity" {
		return true
	}
	s.mu.RLock()
	native := run.nativeID
	s.mu.RUnlock()
	return native == "" || s.matchesAntigravityProject(run.origin, native, run.dir, !strings.HasPrefix(run.id, "agy_"))
}

// Re-check grants on policy changes. An Antigravity index is external to
// MeshDesk, so check the native binding before every live or replayed event.
func (s *Server) streamAccess(run *detachedRun) (func() bool, func()) {
	var epoch uint64
	var checked, allowed bool
	var reader *discovery.AntigravityWorkspaceReader
	closeReader := func() {}
	if run != nil && run.provider == "antigravity" {
		reader = discovery.NewAntigravityWorkspaceReader(s.brainDir)
		closeReader = reader.Close
	}
	return func() bool {
		if run == nil {
			return true
		}
		s.mu.RLock()
		current, native := s.policyEpoch, run.nativeID
		s.mu.RUnlock()
		if !checked || epoch != current {
			p := s.policy()
			_, a := p.resolve(run.dir)
			epoch, allowed, checked = p.epoch, a >= view, true
		}
		return allowed && (reader == nil || native == "" ||
			s.matchAntigravityWorkspace(run.origin, native, run.dir, !strings.HasPrefix(run.id, "agy_"), reader.Lookup))
	}, closeReader
}
