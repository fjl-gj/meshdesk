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
	key := t.Provider + "\x00" + t.Dir + "\x00" + t.ID
	if t.OriginForm != "" {
		key += "\x00" + t.OriginForm
	}
	sum := sha256.Sum256([]byte(key))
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

func (m *Manager) providerLabel(id, origin string) string {
	switch origin {
	case "cli":
		return id + " · CLI"
	case "desktop":
		return id + m.tr(" · 桌面端", " · Desktop")
	default:
		return id
	}
}

func (m *Manager) sessionLabel(icon string, s messaging.Session) string {
	date := ""
	if !s.UpdatedAt.IsZero() {
		date = s.UpdatedAt.Local().Format("01-02") + " "
	}
	return fmt.Sprintf("%s %s %s%s · %s · %s", icon, m.tag(target(s)), date, short(m.project(s.Workdir), 11), m.providerLabel(short(s.ProviderID, 7), s.OriginForm), short(s.Title, 16))
}
