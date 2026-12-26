package weixinbot

import (
	"encoding/json"
	"os"
	"path/filepath"
	"sync"
	"time"
)

type PersistedState struct {
	Subscriptions    []string  `json:"subscriptions,omitempty"`
	RecentIDs        []int64   `json:"recent_ids,omitempty"`
	BotToken         string    `json:"bot_token"`
	ILinkBotID       string    `json:"ilink_bot_id"`
	OwnerUserID      string    `json:"owner_user_id"`
	BaseURL          string    `json:"base_url"`
	UpdatesBuf       string    `json:"updates_buf,omitempty"`
	ActiveSessionID  string    `json:"active_session_id,omitempty"`
	ActiveProvider   string    `json:"active_provider,omitempty"`
	ActiveOrigin     string    `json:"active_origin,omitempty"`
	ActiveTitle      string    `json:"active_title,omitempty"`
	ActiveWorkdir    string    `json:"active_workdir,omitempty"`
	LastContextToken string    `json:"last_context_token,omitempty"`
	ConnectedAt      time.Time `json:"connected_at,omitempty"`
}

type StateStore struct {
	mu    sync.RWMutex
	path  string
	data  PersistedState
	dirty bool // pending inbound deduplication or recipient revocation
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
	v := s.data
	v.Subscriptions = append([]string(nil), v.Subscriptions...)
	v.RecentIDs = append([]int64(nil), v.RecentIDs...)
	return v
}

func (s *StateStore) Save(st PersistedState) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.saveLocked(st)
}
func (s *StateStore) Update(fn func(*PersistedState)) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	st := s.data
	fn(&st)
	return s.saveLocked(st)
}

func (st *PersistedState) clearRecipient() {
	st.ActiveSessionID, st.ActiveProvider, st.ActiveOrigin = "", "", ""
	st.ActiveTitle, st.ActiveWorkdir = "", ""
}

// Unlike grants, revocations cannot be rolled back if the disk is full.
// Keep the cleared target and deduplication window in memory so every later
// save (including the poll cursor) commits them together. Never run a command
// until this write succeeds.
func (s *StateStore) recordInbound(id int64, token string, disarm bool) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if disarm {
		s.data.clearRecipient()
	}
	if id != 0 {
		s.data.RecentIDs = append(s.data.RecentIDs, id)
		if n := len(s.data.RecentIDs); n > maxSeenMsgIDs {
			s.data.RecentIDs = s.data.RecentIDs[n-maxSeenMsgIDs:]
		}
	}
	s.dirty = true
	st := s.data
	if token != "" {
		st.LastContextToken = token
	}
	return s.saveLocked(st)
}

func (s *StateStore) flushInbound() {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.dirty {
		_ = s.saveLocked(s.data)
	}
}

func (s *StateStore) saveLocked(st PersistedState) error {
	if s.path != "" {
		if err := os.MkdirAll(filepath.Dir(s.path), 0700); err != nil {
			return err
		}
		raw, err := json.Marshal(st)
		if err != nil {
			return err
		}
		tmp := s.path + ".tmp"
		if err = os.WriteFile(tmp, raw, 0600); err != nil {
			return err
		}
		if err = os.Rename(tmp, s.path); err != nil {
			os.Remove(tmp)
			return err
		}
	}
	s.data = st
	s.dirty = false
	return nil
}
func (s *StateStore) Clear() error {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.data = PersistedState{}
	s.dirty = false
	if s.path == "" {
		return nil
	}
	if err := os.Remove(s.path); err != nil && !os.IsNotExist(err) {
		return err
	}
	return nil
}
