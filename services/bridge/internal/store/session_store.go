package store

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"
)

type ToolStep struct {
	ToolName string `json:"toolName"`
	Summary  string `json:"summary,omitempty"`
}

type Message struct {
	ID        string     `json:"id"`
	Role      string     `json:"role"` // user | assistant | system
	Content   string     `json:"content"`
	Thought   string     `json:"thought,omitempty"`
	ToolSteps []ToolStep `json:"toolSteps,omitempty"`
	CreatedAt time.Time  `json:"createdAt"`
}

type Session struct {
	ID              string    `json:"id"`
	ProviderID      string    `json:"providerId"`
	ProjectName     string    `json:"projectName,omitempty"`
	Title           string    `json:"title"`
	Workdir         string    `json:"workdir"`
	Model           string    `json:"model,omitempty"`
	PermissionMode  string    `json:"permissionMode,omitempty"` // supervised | auto_edits | full_access
	WorktreeBranch  string    `json:"worktreeBranch,omitempty"`
	RemoteSessionID string    `json:"remoteSessionId,omitempty"`
	OriginForm      string    `json:"originForm,omitempty"` // "" | "desktop" | "cli"
	CreatedAt       time.Time `json:"createdAt"`
	UpdatedAt       time.Time `json:"updatedAt"`
	Messages        []Message `json:"messages"`
}

func deriveProjectName(workdir string) string {
	clean := strings.TrimRight(strings.TrimSpace(workdir), `/\`)
	if clean == "" {
		return ""
	}
	idx := strings.LastIndexAny(clean, `/\`)
	if idx >= 0 && idx+1 < len(clean) {
		return clean[idx+1:]
	}
	return clean
}

func isPlaceholderSessionTitle(title string) bool {
	t := strings.TrimSpace(title)
	if t == "" || t == "未命名会话" || strings.EqualFold(t, "untitled") {
		return true
	}
	if strings.Contains(t, " 会话 ") || strings.Contains(t, " · ") {
		if len(t) >= 5 && t[len(t)-3] == ':' {
			return true
		}
	}
	return false
}

type SessionStore struct {
	mu       sync.RWMutex
	filePath string
	sessions map[string]*Session
}

func NewSessionStore(filePath string) (*SessionStore, error) {
	s := &SessionStore{filePath: filePath, sessions: make(map[string]*Session)}
	if data, err := os.ReadFile(filePath); err == nil && len(data) > 0 {
		var list []*Session
		if err := json.Unmarshal(data, &list); err == nil {
			for _, item := range list {
				s.sessions[item.ID] = item
			}
		}
	}
	return s, nil
}

func (s *SessionStore) List() []*Session {
	s.mu.RLock()
	defer s.mu.RUnlock()
	out := make([]*Session, 0, len(s.sessions))
	for _, sess := range s.sessions {
		copySess := *sess
		copySess.Messages = nil
		out = append(out, &copySess)
	}
	sort.Slice(out, func(i, j int) bool { return out[i].UpdatedAt.After(out[j].UpdatedAt) })
	return out
}

func (s *SessionStore) Get(id string) (*Session, bool) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	sess, ok := s.sessions[id]
	if !ok {
		return nil, false
	}
	copySess := *sess
	copySess.Messages = append([]Message(nil), sess.Messages...)
	return &copySess, true
}

func (s *SessionStore) Create(providerID, title, workdir, model string) *Session {
	s.mu.Lock()
	defer s.mu.Unlock()
	now := time.Now()
	if title == "" {
		title = fmt.Sprintf("%s · %s", providerID, now.Format("15:04"))
	}
	n := now.UnixNano()
	id := fmt.Sprintf("s_%d", n)
	for s.sessions[id] != nil {
		n++
		id = fmt.Sprintf("s_%d", n)
	}
	sess := &Session{
		ID:          id,
		ProviderID:  providerID,
		ProjectName: deriveProjectName(workdir),
		Title:       title,
		Workdir:     workdir,
		Model:       model,
		CreatedAt:   now,
		UpdatedAt:   now,
		Messages:    []Message{},
	}
	s.sessions[sess.ID] = sess
	_ = s.persistLocked()
	snapshot := *sess
	return &snapshot
}

func (s *SessionStore) AppendMessage(sessionID, role, content, remoteID string) error {
	return s.appendMessageWithTrace(sessionID, role, content, remoteID, "", nil)
}

func (s *SessionStore) AppendAssistantMessage(
	sessionID, content, remoteID, thought string,
	steps []ToolStep,
) error {
	return s.appendMessageWithTrace(sessionID, "assistant", content, remoteID, thought, steps)
}

func truncateRunes(s string, max int) string {
	r := []rune(s)
	if len(r) <= max {
		return s
	}
	return string(r[:max]) + "…"
}

func (s *SessionStore) appendMessageWithTrace(
	sessionID, role, content, remoteID, thought string,
	steps []ToolStep,
) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	sess, ok := s.sessions[sessionID]
	if !ok {
		return fmt.Errorf("session not found")
	}
	var cleanSteps []ToolStep
	if len(steps) > 0 {
		limit := len(steps)
		if limit > 24 {
			limit = 24
		}
		cleanSteps = make([]ToolStep, 0, limit)
		for _, st := range steps[:limit] {
			name := truncateRunes(st.ToolName, 80)
			if name == "" {
				name = "tool"
			}
			cleanSteps = append(cleanSteps, ToolStep{
				ToolName: name,
				Summary:  truncateRunes(st.Summary, 240),
			})
		}
	}
	now := time.Now()
	if role == "user" && isPlaceholderSessionTitle(sess.Title) {
		firstLine := strings.TrimSpace(strings.ReplaceAll(strings.ReplaceAll(content, "\r", " "), "\n", " "))
		if firstLine != "" {
			sess.Title = truncateRunes(firstLine, 36)
		}
	}
	if sess.ProjectName == "" && sess.Workdir != "" {
		sess.ProjectName = deriveProjectName(sess.Workdir)
	}
	sess.Messages = append(sess.Messages, Message{
		ID:        fmt.Sprintf("m_%d", now.UnixNano()),
		Role:      role,
		Content:   content,
		Thought:   truncateRunes(thought, 2400),
		ToolSteps: cleanSteps,
		CreatedAt: now,
	})
	if remoteID != "" {
		sess.RemoteSessionID = remoteID
	}
	sess.UpdatedAt = now
	return s.persistLocked()
}

func (s *SessionStore) SetOriginForm(sessionID, originForm string) error {
	originForm = strings.ToLower(strings.TrimSpace(originForm))
	if originForm != "desktop" && originForm != "cli" {
		return nil
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	sess, ok := s.sessions[sessionID]
	if !ok {
		return fmt.Errorf("session not found")
	}
	if sess.OriginForm == originForm {
		return nil
	}
	sess.OriginForm = originForm
	return s.persistLocked()
}

func (s *SessionStore) SetRemoteSessionID(sessionID, remoteID string) error {
	if remoteID == "" {
		return nil
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	sess, ok := s.sessions[sessionID]
	if !ok {
		return fmt.Errorf("session not found")
	}
	if sess.RemoteSessionID == remoteID {
		return nil
	}
	sess.RemoteSessionID = remoteID
	sess.UpdatedAt = time.Now()
	return s.persistLocked()
}

func (s *SessionStore) Delete(id string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	delete(s.sessions, id)
	_ = s.persistLocked()
}

func (s *SessionStore) SetPermissionMode(id, mode string) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	sess, ok := s.sessions[id]
	if !ok {
		return false
	}
	sess.PermissionMode = mode
	_ = s.persistLocked()
	return true
}

func (s *SessionStore) SetWorktreeBranch(id, branch string) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	sess, ok := s.sessions[id]
	if !ok {
		return false
	}
	sess.WorktreeBranch = branch
	_ = s.persistLocked()
	return true
}

func (s *SessionStore) persistLocked() error {
	if err := os.MkdirAll(filepath.Dir(s.filePath), 0o755); err != nil {
		return err
	}
	list := make([]*Session, 0, len(s.sessions))
	for _, sess := range s.sessions {
		list = append(list, sess)
	}
	raw, err := json.MarshalIndent(list, "", "  ")
	if err != nil {
		return err
	}
	tmpPath := s.filePath + ".tmp"
	if err := os.WriteFile(tmpPath, raw, 0o600); err != nil {
		return err
	}
	if err := os.Rename(tmpPath, s.filePath); err != nil {
		_ = os.Remove(tmpPath)
		return os.WriteFile(s.filePath, raw, 0o600)
	}
	return nil
}
