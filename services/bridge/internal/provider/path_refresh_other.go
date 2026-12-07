//go:build !windows

package provider

import (
	"os"
	"path/filepath"
	"strings"
)

// RefreshProcessPath ensures common user/package-manager CLI directories are
// present in PATH so newly installed CLIs are detected without restarting.
func RefreshProcessPath() {
	parts := make([]string, 0, 16)
	seen := make(map[string]struct{}, 16)
	addDir := func(raw string) {
		p := strings.TrimSpace(raw)
		if p == "" {
			return
		}
		key := filepath.Clean(p)
		if _, ok := seen[key]; ok {
			return
		}
		seen[key] = struct{}{}
		parts = append(parts, p)
	}
	for _, mdir := range ManagedRuntimeDirs(GetRuntimeDir()) {
		addDir(mdir)
	}
	for _, seg := range strings.Split(os.Getenv("PATH"), ":") {
		addDir(seg)
	}
	home, _ := os.UserHomeDir()
	for _, extra := range []string{
		filepath.Join(home, ".local", "bin"),
		filepath.Join(home, ".npm-global", "bin"),
		filepath.Join(home, ".opencode", "bin"),
		"/opt/homebrew/bin",
		"/usr/local/bin",
	} {
		if extra != "" {
			if st, err := os.Stat(extra); err == nil && st.IsDir() {
				addDir(extra)
			}
		}
	}
	if len(parts) > 0 {
		_ = os.Setenv("PATH", strings.Join(parts, ":"))
	}
}
