//go:build !windows

package provider

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
)

// OpenProviderTerminal launches an interactive system terminal window with
// MeshDesk's portable runtime directories pre-injected into PATH.
func OpenProviderTerminal(providerID, workdir string) error {
	RefreshProcessPath()
	id := strings.ToLower(strings.TrimSpace(providerID))
	hint := "codex / claude / opencode"
	if id != "" {
		spec, ok := LookupInstallSpec(id)
		if !ok {
			return fmt.Errorf("不支持打开该智能体终端: %s", id)
		}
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

	runPart := fmt.Sprintf("echo \"[MeshDesk AI] Portable CLI ready. Recommended: %s\"", hint)
	if id != "" && strings.TrimSpace(hint) != "" {
		runPart = fmt.Sprintf("echo \"[MeshDesk AI] Running: %s\"\n%s", hint, hint)
	}

	if runtime.GOOS == "darwin" {
		script := fmt.Sprintf("#!/bin/sh\nexport PATH=%q\ncd %q\n%s\nexec \"${SHELL:-/bin/zsh}\" -l\n", os.Getenv("PATH"), dir, runPart)
		tmp := filepath.Join(os.TempDir(), "meshdesk-cli-launch.command")
		if err := os.WriteFile(tmp, []byte(script), 0o700); err != nil {
			return err
		}
		return exec.Command("open", "-a", "Terminal", tmp).Start()
	}

	linuxCmd := fmt.Sprintf("cd %q && echo '[MeshDesk AI] Recommended: %s' && exec \"${SHELL:-/bin/bash}\" -l", dir, hint)
	if id != "" && strings.TrimSpace(hint) != "" {
		linuxCmd = fmt.Sprintf("cd %q && echo '[MeshDesk AI] Running: %s' && %s; exec \"${SHELL:-/bin/bash}\" -l", dir, hint, hint)
	}
	for _, term := range []struct {
		bin  string
		args []string
	}{
		{"x-terminal-emulator", []string{"-e", "sh", "-lc", linuxCmd}},
		{"gnome-terminal", []string{"--working-directory=" + dir, "--", "sh", "-lc", linuxCmd}},
		{"konsole", []string{"--workdir", dir, "-e", "sh", "-lc", linuxCmd}},
		{"xfce4-terminal", []string{"--working-directory=" + dir, "-e", "sh -lc " + fmt.Sprintf("%q", linuxCmd)}},
		{"xterm", []string{"-e", "sh", "-lc", linuxCmd}},
	} {
		if path, err := exec.LookPath(term.bin); err == nil {
			cmd := exec.Command(path, term.args...)
			cmd.Dir = dir
			cmd.Env = os.Environ()
			return cmd.Start()
		}
	}
	return fmt.Errorf("未检测到可用的系统终端程序，请手动打开终端并运行: %s", hint)
}
