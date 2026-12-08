//go:build windows

package provider

import (
	"fmt"
	"os"
	"os/exec"
	"strings"
	"syscall"
)

func sanitizeCmdArg(s string) string {
	r := strings.NewReplacer("\"", "", "&", " ", "|", " ", "<", " ", ">", " ", "%", "", "\r", "", "\n", "")
	return strings.TrimSpace(r.Replace(s))
}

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

	safeTitle := sanitizeCmdArg(title)
	safeHint := sanitizeCmdArg(hint)
	// Use `cmd.exe /c start "<title>" cmd.exe /k ...` with HideWindow on the
	// launcher so Windows allocates a real detached interactive console (CONIN$)
	// instead of inheriting Go os/exec's NUL stdin (which causes `cmd /k` to EOF-exit).
	// When a specific provider is requested, auto-execute its CLI command via `call`
	// (so .cmd shims return cleanly to the prompt on exit) instead of leaving an empty prompt.
	var innerCmd string
	if id != "" && safeHint != "" {
		innerCmd = fmt.Sprintf(
			`echo [MeshDesk AI] Portable CLI ready & echo Running: %s & echo. & call %s`,
			safeHint, safeHint,
		)
	} else {
		innerCmd = fmt.Sprintf(
			`echo [MeshDesk AI] Portable CLI ready (Node.js + npm-global in PATH) & echo Recommended command: %s & echo.`,
			safeHint,
		)
	}
	cmdLine := fmt.Sprintf(`cmd.exe /c start "%s" cmd.exe /k "%s"`, safeTitle, innerCmd)
	cmd := exec.Command("cmd.exe")
	cmd.Dir = dir
	cmd.Env = os.Environ()
	cmd.SysProcAttr = &syscall.SysProcAttr{
		HideWindow: true,
		CmdLine:    cmdLine,
	}
	return cmd.Start()
}
