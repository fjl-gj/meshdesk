//go:build !windows

package provider

import (
	"os"
	"path/filepath"
)

func detectDshDesktopPaths() []string {
	home, _ := os.UserHomeDir()
	return []string{
		"/Applications/DeepSeek Harness.app/Contents/Resources/runtime/cli/bin/dsh",
		filepath.Join(home, "Applications", "DeepSeek Harness.app", "Contents", "Resources", "runtime", "cli", "bin", "dsh"),
		filepath.Join(home, ".npm-global", "bin", "dsh"),
		filepath.Join(home, ".local", "bin", "dsh"),
		"/opt/homebrew/bin/dsh",
		"/usr/local/bin/dsh",
	}
}
