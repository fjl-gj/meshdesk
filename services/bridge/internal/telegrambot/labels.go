package telegrambot

import (
	"crypto/sha256"
	"fmt"
	"path/filepath"
	"strings"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/messaging"
)

// Keep the visible reference at the front of each caption. Native session IDs
// frequently share the entire visible prefix. Never use this label for routing.
func (m *Manager) tag(t Target) string {
	sum := sha256.Sum256([]byte(t.Provider + "\x00" + t.Dir + "\x00" + t.ID))
	full := fmt.Sprintf("%x", sum)
	for n := 8; n < len(full); n += 2 {
		prefix := full[:n]
		if found, used := m.tags[prefix]; !used || found == t {
			m.tags[prefix] = t
			return prefix
		}
	}
	return full
}

// Show parent names only when duplicate project names need disambiguation.
func (m *Manager) project(dir string) string {
	leaf := filepath.Base(dir)
	for _, d := range m.state.Settings.Dirs {
		if d != dir && strings.EqualFold(filepath.Base(d), leaf) {
			return filepath.Base(filepath.Dir(dir)) + "/" + leaf
		}
	}
	return leaf
}

func (m *Manager) sessionLabel(icon string, s messaging.Session) string {
	date := ""
	if !s.UpdatedAt.IsZero() {
		date = s.UpdatedAt.Local().Format("01-02") + " "
	}
	return fmt.Sprintf("%s %s %s%s · %s · %s", icon, m.tag(target(s)), date, short(m.project(s.Workdir), 11), short(s.ProviderID, 7), short(s.Title, 16))
}
