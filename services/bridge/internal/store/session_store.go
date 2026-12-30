package store

import (
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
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
	ID      string `json:"id"`
	Role    string `json:"role"` // user | assistant | system
	Content string `json:"content"`
	// Optional on historical and native messages. Only the running Bridge
	// assigns these values. An execution outcome is not a delivery receipt.
	RunID     string     `json:"runId,omitempty"`
	Outcome   string     `json:"outcome,omitempty"`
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
	digest   [32]byte
	sessions map[string]*Session
}

func NewSessionStore(filePath string) (*SessionStore, error) {
	s := &SessionStore{filePath: filePath, sessions: make(map[string]*Session)}
	data, err := os.ReadFile(filePath)
	if errors.Is(err, os.ErrNotExist) {
		return s, nil
	}
	if err != nil {
		return nil, fmt.Errorf("read session store: %w", err)
	}
	var list []*Session
	if err := json.Unmarshal(data, &list); err != nil || list == nil {
		return nil, fmt.Errorf("invalid session store %s; preserve it and check %s.bak before restoring", filePath, filePath)
	}
	for _, item := range list {
		if item == nil || strings.TrimSpace(item.ID) == "" || s.sessions[item.ID] != nil {
			return nil, fmt.Errorf("invalid or duplicate session in %s", filePath)
		}
		s.sessions[item.ID] = item
	}
	s.digest = sha256.Sum256(data)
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

func (s *SessionStore) Has(id string) bool {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return s.sessions[id] != nil
}

// HasRemote avoids copying and sorting the entire store for every native row.
// Callers must still verify the actual project before treating it as an alias.
func (s *SessionStore) HasRemote(provider, remote string) bool {
	s.mu.RLock()
	defer s.mu.RUnlock()
	for _, sess := range s.sessions {
		if remote != "" && sess.ProviderID == provider && sess.RemoteSessionID == remote {
			return true
		}
	}
	return false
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
	sess, _ := s.CreateSession(providerID, title, workdir, model, SessionOptions{})
	return sess
}

type SessionOptions struct{ OriginForm, PermissionMode, WorktreeBranch string }

func (s *SessionStore) CreateSession(providerID, title, workdir, model string, opt SessionOptions) (*Session, error) {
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
		ID:         id,
		OriginForm: opt.OriginForm, PermissionMode: opt.PermissionMode, WorktreeBranch: opt.WorktreeBranch,
		ProviderID:  providerID,
		ProjectName: deriveProjectName(workdir),
		Title:       title,
		Workdir:     workdir,
		Model:       model,
		CreatedAt:   now,
		UpdatedAt:   now,
		Messages:    []Message{},
	}
	if err := s.commitLocked(sess.ID, sess); err != nil {
		return nil, err
	}
	snapshot := *sess
	return &snapshot, nil
}

func (s *SessionStore) AppendMessage(sessionID, role, content, remoteID string) error {
	return s.appendMessage(sessionID, remoteID, Message{Role: role, Content: content})
}

func (s *SessionStore) AppendAssistantMessage(
	sessionID, content, remoteID, thought string,
	steps []ToolStep,
) error {
	return s.appendMessage(sessionID, remoteID, Message{
		Role: "assistant", Content: content, Thought: thought, ToolSteps: steps,
	})
}

// AppendTurnMessage associates a Bridge prompt or a saved reply with the
// same run ID used by its event stream. Never guess from content or position.
func (s *SessionStore) AppendTurnMessage(sessionID, remoteID string, msg Message) error {
	if strings.TrimSpace(msg.RunID) == "" || msg.RunID != strings.TrimSpace(msg.RunID) ||
		!(msg.Role == "user" && msg.Outcome == "" ||
			msg.Role == "assistant" && (msg.Outcome == "succeeded" || msg.Outcome == "cancelled" ||
				msg.Outcome == "failed" || msg.Outcome == "rejected")) {
		return errors.New("invalid turn receipt")
	}
	return s.appendMessage(sessionID, remoteID, msg)
}

func truncateRunes(s string, max int) string {
	r := []rune(s)
	if len(r) <= max {
		return s
	}
	return string(r[:max]) + "…"
}

func (s *SessionStore) appendMessage(sessionID, remoteID string, msg Message) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	original, ok := s.sessions[sessionID]
	if !ok {
		return fmt.Errorf("session not found")
	}
	sess := *original
	if msg.RunID != "" {
		previousRole := ""
		for i := len(sess.Messages) - 1; i >= 0; i-- {
			if m := sess.Messages[i]; m.RunID == msg.RunID {
				previousRole = m.Role
				break
			}
		}
		if msg.Role == "user" && previousRole != "" || msg.Role == "assistant" && previousRole != "user" {
			return errors.New("duplicate or unmatched turn message")
		}
	}
	steps := msg.ToolSteps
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
	if msg.Role == "user" && isPlaceholderSessionTitle(sess.Title) {
		firstLine := strings.TrimSpace(strings.ReplaceAll(strings.ReplaceAll(msg.Content, "\r", " "), "\n", " "))
		if firstLine != "" {
			sess.Title = truncateRunes(firstLine, 36)
		}
	}
	if sess.ProjectName == "" && sess.Workdir != "" {
		sess.ProjectName = deriveProjectName(sess.Workdir)
	}
	msg.ID = fmt.Sprintf("m_%d", now.UnixNano())
	msg.Thought = truncateRunes(msg.Thought, 2400)
	msg.ToolSteps = cleanSteps
	msg.CreatedAt = now
	sess.Messages = append(sess.Messages[:len(sess.Messages):len(sess.Messages)], msg)
	if remoteID != "" {
		if err := s.checkRemoteLocked(&sess, remoteID); err != nil {
			return err
		}
		sess.RemoteSessionID = remoteID
	}
	sess.UpdatedAt = now
	return s.commitLocked(sessionID, &sess)
}

func (s *SessionStore) SetOriginForm(sessionID, originForm string) error {
	originForm = strings.ToLower(strings.TrimSpace(originForm))
	if originForm != "desktop" && originForm != "cli" {
		return nil
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	original, ok := s.sessions[sessionID]
	if !ok {
		return fmt.Errorf("session not found")
	}
	sess := *original
	if sess.OriginForm == originForm {
		return nil
	}
	if sess.OriginForm != "" {
		return errors.New("session origin already bound")
	}
	sess.OriginForm = originForm
	return s.commitLocked(sessionID, &sess)
}

func workspaceKey(dir string) string {
	if real, err := filepath.EvalSymlinks(dir); err == nil {
		dir = real
	}
	if runtime.GOOS == "windows" {
		dir = strings.ToLower(dir)
	}
	return filepath.Clean(dir)
}

// Check and commit under the same store lock, including the message append
// path. A runtime label is not a distinct history for shared stores (Codex).
func (s *SessionStore) checkRemoteLocked(sess *Session, remote string) error {
	if sess.RemoteSessionID != "" {
		if sess.RemoteSessionID != remote {
			return errors.New("session already bound to another native thread")
		}
		return nil
	}
	for _, other := range s.sessions {
		if other.ID == sess.ID || other.ProviderID != sess.ProviderID || other.RemoteSessionID != remote {
			continue
		}
		if sess.ProviderID == "antigravity" && sess.OriginForm != "" && other.OriginForm != "" && sess.OriginForm != other.OriginForm {
			continue
		}
		if workspaceKey(other.Workdir) == workspaceKey(sess.Workdir) {
			return errors.New("native thread already bound to another session")
		}
	}
	return nil
}

func (s *SessionStore) SetRemoteSessionID(sessionID, remoteID string) error {
	if remoteID == "" {
		return nil
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	original, ok := s.sessions[sessionID]
	if !ok {
		return fmt.Errorf("session not found")
	}
	sess := *original
	if sess.RemoteSessionID == remoteID {
		return nil
	}
	if err := s.checkRemoteLocked(&sess, remoteID); err != nil {
		return err
	}
	sess.RemoteSessionID = remoteID
	sess.UpdatedAt = time.Now()
	return s.commitLocked(sessionID, &sess)
}

func (s *SessionStore) Delete(id string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.sessions[id] == nil {
		return os.ErrNotExist
	}
	return s.commitLocked(id, nil)
}

func (s *SessionStore) SetPermissionMode(id, mode string) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.sessions[id] == nil {
		return false
	}
	next := *s.sessions[id]
	next.PermissionMode = mode
	return s.commitLocked(id, &next) == nil
}

func (s *SessionStore) SetWorktreeBranch(id, branch string) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.sessions[id] == nil {
		return false
	}
	next := *s.sessions[id]
	next.WorktreeBranch = branch
	return s.commitLocked(id, &next) == nil
}

// Readers only see a mutation after its complete snapshot has been replaced.
func (s *SessionStore) commitLocked(id string, next *Session) error {
	prev := s.sessions[id]
	if next == nil {
		delete(s.sessions, id)
	} else {
		s.sessions[id] = next
	}
	if err := s.persistLocked(); err != nil {
		if prev == nil {
			delete(s.sessions, id)
		} else {
			s.sessions[id] = prev
		}
		return err
	}
	return nil
}

func replaceStoreFile(path string, raw []byte) error {
	f, err := os.CreateTemp(filepath.Dir(path), ".session-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	if _, err = f.Write(raw); err == nil {
		err = f.Sync()
	}
	if closeErr := f.Close(); err == nil {
		err = closeErr
	}
	if err != nil {
		return err
	}
	return os.Rename(f.Name(), path)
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
	// Never rotate an externally changed or unreadable file into the backup.
	prior, err := os.ReadFile(s.filePath)
	switch {
	case errors.Is(err, os.ErrNotExist) && s.digest == [32]byte{}:
	case err != nil:
		return err
	case sha256.Sum256(prior) != s.digest:
		return errors.New("session store changed on disk")
	default:
		if err = replaceStoreFile(s.filePath+".bak", prior); err != nil {
			return fmt.Errorf("backup sessions: %w", err)
		}
	}
	if err = replaceStoreFile(s.filePath, raw); err != nil {
		return err
	}
	s.digest = sha256.Sum256(raw)
	return nil
}
