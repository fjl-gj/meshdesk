//go:build windows

package provider

import (
	"os"
	"path/filepath"
	"strings"

	"golang.org/x/sys/windows/registry"
)

// detectCodexDesktopPaths finds the embedded codex.exe shipped by the official
// OpenAI Codex Windows Desktop App (MSIX/AppX), which is often newer than a
// stale standalone CLI in PATH.
func detectCodexDesktopPaths() []string {
	var out []string
	const pkgReg = `Software\Classes\Local Settings\Software\Microsoft\Windows\CurrentVersion\AppModel\Repository\Packages`
	k, err := registry.OpenKey(registry.CURRENT_USER, pkgReg, registry.ENUMERATE_SUB_KEYS)
	if err == nil {
		names, _ := k.ReadSubKeyNames(-1)
		_ = k.Close()
		for _, name := range names {
			if !strings.HasPrefix(name, "OpenAI.Codex_") {
				continue
			}
			sk, err := registry.OpenKey(registry.CURRENT_USER, pkgReg+`\`+name, registry.QUERY_VALUE)
			if err != nil {
				continue
			}
			root, _, _ := sk.GetStringValue("PackageRootFolder")
			_ = sk.Close()
			if root != "" {
				exe := filepath.Join(root, "app", "resources", "codex.exe")
				if _, err := os.Stat(exe); err == nil {
					out = append(out, exe)
				}
			}
		}
	}
	if localApp := os.Getenv("LOCALAPPDATA"); localApp != "" {
		cand := filepath.Join(localApp, "Programs", "Codex", "bin", "codex.exe")
		if _, err := os.Stat(cand); err == nil {
			out = append(out, cand)
		}
	}
	return out
}
