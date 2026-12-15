package weixinbot

import (
	"encoding/json"
	"os"
	"path/filepath"
	"sync"
	"time"
)

type PersistedState struct {
	BotToken         string    `json:"bot_token"`
	ILinkBotID       string    `json:"ilink_bot_id"`
	OwnerUserID      string    `json:"owner_user_id"`
	BaseURL          string    `json:"base_url"`
	UpdatesBuf       string    `json:"updates_buf,omitempty"`
	ActiveSessionID  string    `json:"active_session_id,omitempty"`
	ActiveProvider   string    `json:"active_provider,omitempty"`
	ActiveTitle      string    `json:"active_title,omitempty"`
	ActiveWorkdir    string    `json:"active_workdir,omitempty"`
	LastContextToken string    `json:"last_context_token,omitempty"`
	ConnectedAt      time.Time `json:"connected_at,omitempty"`
}

type StateStore struct {
	mu   sync.RWMutex
	path string
	data PersistedState
}

func NewStateStore(path string) *StateStore {
	s := &StateStore{path: path}
	s.load()
	return s
}

func (s *StateStore) load() {
	if s.path == "" {
		return
	}
	raw, err := os.ReadFile(s.path)
	if err != nil {
		return
	}
	var st PersistedState
	if json.Unmarshal(raw, &st) == nil {
		s.data = st
	}
}

func (s *StateStore) Get() PersistedState {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return s.data
}

func (s *StateStore) Save(st PersistedState) error {
	s.mu.Lock()
	s.data = st
	path := s.path
	s.mu.Unlock()
	if path == "" {
		return nil
	}
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		return err
	}
	raw, err := json.MarshalIndent(st, "", "  ")
	if err != nil {
		return err
	}
	return os.WriteFile(path, raw, 0600)
}

func (s *StateStore) Update(fn func(*PersistedState)) error {
	s.mu.Lock()
	fn(&s.data)
	st := s.data
	path := s.path
	s.mu.Unlock()
	if path == "" {
		return nil
	}
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		return err
	}
	raw, err := json.MarshalIndent(st, "", "  ")
	if err != nil {
		return err
	}
	return os.WriteFile(path, raw, 0600)
}

func (s *StateStore) Clear() error {
	s.mu.Lock()
	s.data = PersistedState{}
	path := s.path
	s.mu.Unlock()
	if path == "" {
		return nil
	}
	_ = os.Remove(path)
	return nil
}
