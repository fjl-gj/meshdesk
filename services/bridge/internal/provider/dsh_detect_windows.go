//go:build windows

package provider

import (
	"os"
	"path/filepath"
	"strings"

	"golang.org/x/sys/windows/registry"
)

func detectDshDesktopPaths() []string {
	var out []string
	roots := []registry.Key{registry.CURRENT_USER, registry.LOCAL_MACHINE}
	subPaths := []string{
		`Software\Microsoft\Windows\CurrentVersion\Uninstall`,
		`Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall`,
	}
	for _, root := range roots {
		for _, sub := range subPaths {
			k, err := registry.OpenKey(root, sub, registry.ENUMERATE_SUB_KEYS)
			if err != nil {
				continue
			}
			names, _ := k.ReadSubKeyNames(-1)
			_ = k.Close()
			for _, name := range names {
				sk, err := registry.OpenKey(root, sub+`\`+name, registry.QUERY_VALUE)
				if err != nil {
					continue
				}
				disp, _, _ := sk.GetStringValue("DisplayName")
				loc, _, _ := sk.GetStringValue("InstallLocation")
				_ = sk.Close()
				if loc != "" && strings.Contains(strings.ToLower(disp), "deepseek") {
					out = append(out, filepath.Join(loc, "resources", "runtime", "cli", "bin", "dsh.cmd"))
				}
			}
		}
	}
	localApp := os.Getenv("LOCALAPPDATA")
	appData := os.Getenv("APPDATA")
	out = append(out,
		filepath.Join(localApp, "Programs", "DeepSeek Harness", "resources", "runtime", "cli", "bin", "dsh.cmd"),
		filepath.Join(localApp, "Programs", "DeepseekHarness", "resources", "runtime", "cli", "bin", "dsh.cmd"),
		`C:\Program Files\DeepSeek Harness\resources\runtime\cli\bin\dsh.cmd`,
		`D:\app_install\DeepseekHarness\resources\runtime\cli\bin\dsh.cmd`,
		filepath.Join(appData, "npm", "dsh.cmd"),
		filepath.Join(appData, "npm", "dsh.exe"),
		`D:\sys_install\dsh\dsh.exe`,
	)
	return out
}
