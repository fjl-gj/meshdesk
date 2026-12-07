//go:build windows

package provider

import (
	"fmt"
	"os"
	"os/exec"
	"strings"
	"syscall"
)

const createNewConsole = 0x00000010

// OpenProviderTerminal launches a visible interactive Windows console window
// with MeshDesk's portable runtime directories (Node.js / npm-global / Git)
// pre-injected into PATH so users can directly run `codex login`, `claude`, etc.
func OpenProviderTerminal(providerID, workdir string) error {
	RefreshProcessPath()
	id := strings.ToLower(strings.TrimSpace(providerID))
	title := "MeshDesk CLI"
	hint := "codex / claude / opencode"
	if id != "" {
		spec, ok := LookupInstallSpec(id)
		if !ok {
			return fmt.Errorf("不支持打开该智能体终端: %s", id)
		}
		title = "MeshDesk CLI - " + strings.ToUpper(spec.ID)
		if strings.TrimSpace(spec.LoginHint) != "" {
			hint = spec.LoginHint
		} else {
			hint = spec.ID
		}
	}
	dir := strings.TrimSpace(workdir)
	if dir == "" {
		dir, _ = os.UserHomeDir()
	} else if st, err := os.Stat(dir); err != nil || !st.IsDir() {
		dir, _ = os.UserHomeDir()
	}

	banner := fmt.Sprintf(
		"title %s & echo [MeshDesk AI] Portable CLI environment ready (Node.js + npm-global in PATH) & echo Recommended command: %s & echo.",
		title, hint,
	)
	cmd := exec.Command("cmd.exe", "/k", banner)
	cmd.Dir = dir
	cmd.Env = os.Environ()
	cmd.SysProcAttr = &syscall.SysProcAttr{CreationFlags: createNewConsole}
	return cmd.Start()
}
