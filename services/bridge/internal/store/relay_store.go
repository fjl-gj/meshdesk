package store

import (
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
)

type RelayProfile struct {
	ID         string `json:"id"`
	Name       string `json:"name"`
	URL        string `json:"url"`
	Secret     string `json:"secret"`
	NodeID     string `json:"nodeId"`
	GhProxy    string `json:"ghProxy,omitempty"`
	SSHHost    string `json:"sshHost,omitempty"`
	SSHPort    int    `json:"sshPort,omitempty"`
	SSHUser    string `json:"sshUser,omitempty"`
	SSHKeyPath string `json:"sshKeyPath,omitempty"`
}

type relayFile struct {
	ActiveID string         `json:"activeId"`
	Items    []RelayProfile `json:"items"`
}

type RelayStore struct {
	mu       sync.RWMutex
	path     string
	activeID string
	items    []RelayProfile
}

func NewRelayStore(path string) *RelayStore {
	s := &RelayStore{path: path}
	s.load()
	return s
}

func (s *RelayStore) load() {
	raw, err := os.ReadFile(s.path)
	if err != nil {
		return
	}
	var f relayFile
	if json.Unmarshal(raw, &f) == nil {
		s.activeID = f.ActiveID
		s.items = f.Items
	}
}

func (s *RelayStore) saveLocked() error {
	_ = os.MkdirAll(filepath.Dir(s.path), 0o700)
	raw, err := json.MarshalIndent(relayFile{ActiveID: s.activeID, Items: s.items}, "", "  ")
	if err != nil {
		return err
	}
	return os.WriteFile(s.path, raw, 0o600)
}

func (s *RelayStore) SeedDefault(relayURL, secret, nodeID string) {
	u := strings.TrimRight(strings.TrimSpace(relayURL), "/")
	if u == "" {
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	for i := range s.items {
		if strings.EqualFold(s.items[i].URL, u) {
			if s.activeID == "" {
				s.activeID = s.items[i].ID
				_ = s.saveLocked()
			}
			return
		}
	}
	host := u
	if parsed, err := url.Parse(u); err == nil && parsed.Host != "" {
		host = parsed.Host
	}
	item := RelayProfile{
		ID:      newRelayID(),
		Name:    "默认中继 (" + host + ")",
		URL:     u,
		Secret:  strings.TrimSpace(secret),
		NodeID:  strings.TrimSpace(nodeID),
		GhProxy: "https://gh-proxy.org/",
	}
	s.items = append([]RelayProfile{item}, s.items...)
	s.activeID = item.ID
	_ = s.saveLocked()
}

func newRelayID() string {
	b := make([]byte, 4)
	_, _ = rand.Read(b)
	return "rly_" + hex.EncodeToString(b)
}

func (s *RelayStore) List() (string, []RelayProfile) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	out := make([]RelayProfile, len(s.items))
	copy(out, s.items)
	return s.activeID, out
}

func (s *RelayStore) Get(id string) (RelayProfile, bool) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	for _, it := range s.items {
		if it.ID == id {
			return it, true
		}
	}
	return RelayProfile{}, false
}

func (s *RelayStore) Active() (RelayProfile, bool) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	for _, it := range s.items {
		if it.ID == s.activeID {
			return it, true
		}
	}
	return RelayProfile{}, false
}

func (s *RelayStore) Upsert(in RelayProfile) (RelayProfile, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	in.URL = strings.TrimRight(strings.TrimSpace(in.URL), "/")
	in.Name = strings.TrimSpace(in.Name)
	in.NodeID = strings.TrimSpace(in.NodeID)
	in.Secret = strings.TrimSpace(in.Secret)
	in.GhProxy = strings.TrimSpace(in.GhProxy)
	in.SSHHost = strings.TrimSpace(in.SSHHost)
	in.SSHUser = strings.TrimSpace(in.SSHUser)
	in.SSHKeyPath = strings.TrimSpace(in.SSHKeyPath)
	if in.SSHPort < 0 || in.SSHPort > 65535 {
		in.SSHPort = 0
	}
	if in.Name == "" {
		in.Name = in.URL
	}
	for i := range s.items {
		if s.items[i].ID == in.ID && in.ID != "" {
			if in.Secret == "" {
				in.Secret = s.items[i].Secret
			}
			s.items[i] = in
			return in, s.saveLocked()
		}
	}
	in.ID = newRelayID()
	s.items = append(s.items, in)
	return in, s.saveLocked()
}

func (s *RelayStore) Delete(id string) (wasActive bool, err error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	out := s.items[:0]
	for _, it := range s.items {
		if it.ID != id {
			out = append(out, it)
		}
	}
	s.items = out
	if s.activeID == id {
		s.activeID = ""
		wasActive = true
	}
	return wasActive, s.saveLocked()
}

func (s *RelayStore) SetActive(id string) (RelayProfile, bool, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if id == "" {
		s.activeID = ""
		return RelayProfile{}, false, s.saveLocked()
	}
	for _, it := range s.items {
		if it.ID == id {
			s.activeID = id
			return it, true, s.saveLocked()
		}
	}
	return RelayProfile{}, false, os.ErrNotExist
}
