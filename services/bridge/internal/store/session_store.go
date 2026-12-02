package store

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"sync"
	"time"
)

type Message struct {
	ID        string    `json:"id"`
	Role      string    `json:"role"` // user | assistant | system
	Content   string    `json:"content"`
	CreatedAt time.Time `json:"createdAt"`
}

type Session struct {
	ID              string    `json:"id"`
	ProviderID      string    `json:"providerId"`
	Title           string    `json:"title"`
	Workdir         string    `json:"workdir"`
	Model           string    `json:"model,omitempty"`
	RemoteSessionID string    `json:"remoteSessionId,omitempty"`
	CreatedAt       time.Time `json:"createdAt"`
	UpdatedAt       time.Time `json:"updatedAt"`
	Messages        []Message `json:"messages"`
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
		title = fmt.Sprintf("%s 会话 %s", providerID, now.Format("15:04"))
	}
	sess := &Session{
		ID:         fmt.Sprintf("s_%d", now.UnixNano()),
		ProviderID: providerID,
		Title:      title,
		Workdir:    workdir,
		Model:      model,
		CreatedAt:  now,
		UpdatedAt:  now,
		Messages:   []Message{},
	}
	s.sessions[sess.ID] = sess
	_ = s.persistLocked()
	return sess
}

func (s *SessionStore) AppendMessage(sessionID, role, content, remoteID string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	sess, ok := s.sessions[sessionID]
	if !ok {
		return fmt.Errorf("session not found")
	}
	now := time.Now()
	sess.Messages = append(sess.Messages, Message{
		ID:        fmt.Sprintf("m_%d", now.UnixNano()),
		Role:      role,
		Content:   content,
		CreatedAt: now,
	})
	if remoteID != "" {
		sess.RemoteSessionID = remoteID
	}
	sess.UpdatedAt = now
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
	return os.WriteFile(s.filePath, raw, 0o600)
}
