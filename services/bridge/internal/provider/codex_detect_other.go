//go:build !windows

package provider

import (
	"os"
	"path/filepath"
)

func detectCodexDesktopPaths() []string {
	cands := []string{
		"/Applications/Codex.app/Contents/Resources/codex",
	}
	var out []string
	for _, p := range cands {
		if _, err := os.Stat(p); err == nil {
			out = append(out, p)
		}
	}
	if home, err := os.UserHomeDir(); err == nil && home != "" {
		p := filepath.Join(home, "Applications", "Codex.app", "Contents", "Resources", "codex")
		if _, err := os.Stat(p); err == nil {
			out = append(out, p)
		}
	}
	return out
}
