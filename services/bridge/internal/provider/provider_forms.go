package provider

import (
	"os"
	"path/filepath"
	"strings"
)

// detectProviderForms determines whether CLI and/or Desktop installations exist on host.
func detectProviderForms(id, binPath string, available bool) (hasCLI, hasDesktop bool) {
	lowBin := strings.ToLower(strings.TrimSpace(binPath))
	home, _ := os.UserHomeDir()
	exists := func(p string) bool {
		if p == "" {
			return false
		}
		_, err := os.Stat(p)
		return err == nil
	}

	switch strings.ToLower(strings.TrimSpace(id)) {
	case "codex":
		if strings.Contains(lowBin, "windowsapps") || strings.Contains(lowBin, "codex.app") {
			hasDesktop = true
		} else if available {
			hasCLI = true
		}
		for _, p := range detectCodexDesktopPaths() {
			if exists(p) {
				hasDesktop = true
				break
			}
		}
		if p, _ := detectBinary("codex.cmd", "codex"); p != "" && !strings.Contains(strings.ToLower(p), "windowsapps") {
			hasCLI = true
		}
	case "antigravity":
		hasCLI = available
		if home != "" && exists(filepath.Join(home, ".gemini", "antigravity", "conversation_summaries.db")) {
			hasDesktop = true
		}
	case "dsh":
		if strings.Contains(lowBin, "deepseek") && strings.Contains(lowBin, "resources") {
			hasDesktop = true
		} else if available {
			hasCLI = true
		}
		for _, p := range detectDshDesktopPaths() {
			lp := strings.ToLower(p)
			if strings.Contains(lp, "resources") && exists(p) {
				hasDesktop = true
				break
			}
		}
	case "workbuddy":
		if strings.Contains(lowBin, "app.asar.unpacked") || strings.Contains(lowBin, ".workbuddy") {
			hasDesktop = true
		} else if available {
			hasCLI = true
		}
		if home != "" && exists(filepath.Join(home, ".workbuddy")) {
			hasDesktop = true
		}
	default:
		hasCLI = available
	}
	return hasCLI, hasDesktop
}
