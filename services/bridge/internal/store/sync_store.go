package store

import (
	"encoding/json"
	"os"
	"path/filepath"
	"sync"
	"time"
)

type PromptTemplateItem struct {
	ID       string `json:"id"`
	Title    string `json:"title"`
	Prompt   string `json:"prompt"`
	AutoSend bool   `json:"autoSend,omitempty"`
}

type WorkspaceSyncState struct {
	PromptTemplates   []PromptTemplateItem `json:"promptTemplates,omitempty"`
	WatchedSessions   []string             `json:"watchedSessions,omitempty"`
	CollapsedProjects []string             `json:"collapsedProjects,omitempty"`
	UpdatedAt         time.Time            `json:"updatedAt"`
}

type SyncStore struct {
	mu    sync.RWMutex
	path  string
	state WorkspaceSyncState
}

func NewSyncStore(path string) *SyncStore {
	s := &SyncStore{path: path}
	s.load()
	return s
}

func (s *SyncStore) load() {
	if s.path == "" {
		return
	}
	raw, err := os.ReadFile(s.path)
	if err != nil {
		return
	}
	var st WorkspaceSyncState
	if json.Unmarshal(raw, &st) == nil {
		s.state = st
	}
}

func (s *SyncStore) Get() WorkspaceSyncState {
	s.mu.RLock()
	defer s.mu.RUnlock()
	out := WorkspaceSyncState{
		UpdatedAt: s.state.UpdatedAt,
	}
	if len(s.state.PromptTemplates) > 0 {
		out.PromptTemplates = append([]PromptTemplateItem(nil), s.state.PromptTemplates...)
	}
	if len(s.state.WatchedSessions) > 0 {
		out.WatchedSessions = append([]string(nil), s.state.WatchedSessions...)
	}
	if len(s.state.CollapsedProjects) > 0 {
		out.CollapsedProjects = append([]string(nil), s.state.CollapsedProjects...)
	}
	return out
}

func (s *SyncStore) Update(patch struct {
	PromptTemplates   *[]PromptTemplateItem `json:"promptTemplates"`
	WatchedSessions   *[]string             `json:"watchedSessions"`
	CollapsedProjects *[]string             `json:"collapsedProjects"`
}) (WorkspaceSyncState, error) {
	s.mu.Lock()
	if patch.PromptTemplates != nil {
		s.state.PromptTemplates = append([]PromptTemplateItem(nil), (*patch.PromptTemplates)...)
	}
	if patch.WatchedSessions != nil {
		s.state.WatchedSessions = append([]string(nil), (*patch.WatchedSessions)...)
	}
	if patch.CollapsedProjects != nil {
		s.state.CollapsedProjects = append([]string(nil), (*patch.CollapsedProjects)...)
	}
	s.state.UpdatedAt = time.Now().UTC()
	err := s.persistLocked()
	s.mu.Unlock()
	return s.Get(), err
}

func (s *SyncStore) Flush() error {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.persistLocked()
}

func (s *SyncStore) persistLocked() error {
	if s.path == "" {
		return nil
	}
	if err := os.MkdirAll(filepath.Dir(s.path), 0o700); err != nil {
		return err
	}
	data, err := json.MarshalIndent(s.state, "", "  ")
	if err != nil {
		return err
	}
	tmp := s.path + ".tmp"
	if err := os.WriteFile(tmp, data, 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, s.path)
}
