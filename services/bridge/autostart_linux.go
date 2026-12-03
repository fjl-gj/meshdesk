//go:build desktop && linux

package main

import (
	"fmt"
	"os"
	"path/filepath"
)

func linuxAutostartPath() (string, error) {
	cfg := os.Getenv("XDG_CONFIG_HOME")
	if cfg == "" {
		home, err := os.UserHomeDir()
		if err != nil {
			return "", err
		}
		cfg = filepath.Join(home, ".config")
	}
	return filepath.Join(cfg, "autostart", "meshdesk.desktop"), nil
}

func getAutoStartEnabled() bool {
	p, err := linuxAutostartPath()
	if err != nil {
		return false
	}
	_, err = os.Stat(p)
	return err == nil
}

func setAutoStartEnabled(enable bool) error {
	p, err := linuxAutostartPath()
	if err != nil {
		return err
	}
	if !enable {
		err = os.Remove(p)
		if os.IsNotExist(err) {
			return nil
		}
		return err
	}
	exe, err := os.Executable()
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
		return err
	}
	entry := fmt.Sprintf(`[Desktop Entry]
Type=Application
Name=MeshDesk
Comment=Zero-Trust E2EE AI Agent Control Plane
Exec=%q
Terminal=false
X-GNOME-Autostart-enabled=true
`, exe)
	return os.WriteFile(p, []byte(entry), 0o644)
}
