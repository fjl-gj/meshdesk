//go:build windows

package provider

import (
	"os"
	"path/filepath"
	"strings"

	"golang.org/x/sys/windows/registry"
)

// RefreshProcessPath merges current process PATH with live Windows Machine/User
// registry PATH entries and common CLI install directories so newly installed
// tools (Node.js, npm global bins, ~/.local/bin, etc.) are detected without
// restarting MeshDesk.
func RefreshProcessPath() {
	parts := make([]string, 0, 32)
	seen := make(map[string]struct{}, 32)
	addDir := func(raw string) {
		p := strings.TrimSpace(os.ExpandEnv(strings.Trim(raw, `"`)))
		if p == "" {
			return
		}
		key := strings.ToLower(filepath.Clean(p))
		if _, ok := seen[key]; ok {
			return
		}
		seen[key] = struct{}{}
		parts = append(parts, p)
	}
	addList := func(val string) {
		for _, seg := range strings.Split(val, ";") {
			addDir(seg)
		}
	}

	for _, mdir := range ManagedRuntimeDirs(GetRuntimeDir()) {
		addDir(mdir)
	}
	addList(os.Getenv("PATH"))

	readRegPath := func(root registry.Key, subkey string) {
		k, err := registry.OpenKey(root, subkey, registry.QUERY_VALUE)
		if err != nil {
			return
		}
		defer k.Close()
		if val, _, err := k.GetStringValue("Path"); err == nil {
			addList(val)
		}
	}
	readRegPath(registry.CURRENT_USER, `Environment`)
	readRegPath(registry.LOCAL_MACHINE, `SYSTEM\CurrentControlSet\Control\Session Manager\Environment`)

	home, _ := os.UserHomeDir()
	appData := os.Getenv("APPDATA")
	localApp := os.Getenv("LOCALAPPDATA")
	for _, extra := range []string{
		filepath.Join(appData, "npm"),
		filepath.Join(home, ".local", "bin"),
		filepath.Join(home, ".opencode", "bin"),
		filepath.Join(localApp, "Programs", "nodejs"),
		`C:\Program Files\nodejs`,
	} {
		if extra != "" {
			if st, err := os.Stat(extra); err == nil && st.IsDir() {
				addDir(extra)
			}
		}
	}

	if len(parts) > 0 {
		_ = os.Setenv("PATH", strings.Join(parts, ";"))
	}
}
