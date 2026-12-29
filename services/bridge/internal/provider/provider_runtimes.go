package provider

import (
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strings"
)

func fileExists(p string) bool {
	if strings.TrimSpace(p) == "" {
		return false
	}
	st, err := os.Stat(p)
	return err == nil && !st.IsDir()
}

func pathExists(p string) bool {
	if strings.TrimSpace(p) == "" {
		return false
	}
	_, err := os.Stat(p)
	return err == nil
}

func firstExistingPath(paths ...string) string {
	for _, p := range paths {
		if p != "" && pathExists(p) {
			return p
		}
	}
	return ""
}

// detectProviderRuntimes probes Desktop and CLI runtimes independently for a provider.
func detectProviderRuntimes(id string, info ProviderInfo, pref ProviderPref) (desktop, cli RuntimeInfo) {
	home, _ := os.UserHomeDir()
	localApp := os.Getenv("LOCALAPPDATA")
	progFiles := os.Getenv("ProgramFiles")
	appData := os.Getenv("APPDATA")

	switch strings.ToLower(strings.TrimSpace(id)) {
	case "antigravity":
		if info.BinaryPath != "" {
			cli = RuntimeInfo{Available: true, BinaryPath: info.BinaryPath, Version: NormalizeSemver(info.Version)}
		}
		deskPath := firstExistingPath(
			filepath.Join(localApp, "Programs", "Antigravity", "Antigravity.exe"),
			"/Applications/Antigravity.app",
			filepath.Join(home, ".gemini", "antigravity", "conversation_summaries.db"),
			filepath.Join(home, ".gemini", "antigravity", "brain"),
		)
		if deskPath != "" {
			desktop = RuntimeInfo{Available: true, BinaryPath: deskPath, Version: NormalizeSemver(info.Version)}
		}
	case "codex":
		if p, v := detectBinary("codex", "codex.cmd", "codex.exe"); p != "" {
			lp := strings.ToLower(p)
			if !strings.Contains(lp, "windowsapps") && !strings.Contains(lp, "codex.app") {
				cli = RuntimeInfo{Available: true, BinaryPath: p, Version: NormalizeSemver(v)}
			}
		}
		for _, cand := range detectCodexDesktopPaths() {
			if !fileExists(cand) {
				continue
			}
			if bin, ver := detectBinary(cand); bin != "" {
				if !desktop.Available || isNewerCodexVersion(ver, desktop.Version) {
					desktop = RuntimeInfo{Available: true, BinaryPath: bin, Version: NormalizeSemver(ver)}
				}
			}
		}
	case "dsh":
		if p, v := detectBinary("dsh", "dsh.cmd", "dsh.exe"); p != "" {
			lp := strings.ToLower(p)
			if !(strings.Contains(lp, "deepseek") && strings.Contains(lp, "resources")) {
				cli = RuntimeInfo{Available: true, BinaryPath: p, Version: NormalizeSemver(v)}
			}
		}
		for _, cand := range detectDshDesktopPaths() {
			if strings.Contains(strings.ToLower(cand), "resources") && fileExists(cand) {
				bin, ver := detectBinary(cand)
				if bin == "" {
					bin = cand
				}
				desktop = RuntimeInfo{Available: true, BinaryPath: bin, Version: NormalizeSemver(ver)}
				break
			}
		}
	case "opencode":
		if p, v := detectBinary("opencode", "opencode.cmd", "opencode.exe"); p != "" {
			if !strings.Contains(strings.ToLower(p), "resources") {
				cli = RuntimeInfo{Available: true, BinaryPath: p, Version: NormalizeSemver(v)}
			}
		}
		if !cli.Available {
			cand := filepath.Join(home, ".opencode", "bin", "opencode")
			if runtime.GOOS == "windows" {
				cand = filepath.Join(home, ".opencode", "bin", "opencode.exe")
			}
			if fileExists(cand) {
				bin, ver := detectBinary(cand)
				if bin == "" {
					bin = cand
				}
				cli = RuntimeInfo{Available: true, BinaryPath: bin, Version: NormalizeSemver(ver)}
			}
		}
		deskBin := firstExistingPath(
			filepath.Join(localApp, "Programs", "@opencode-aidesktop", "resources", "opencode-cli.exe"),
			filepath.Join(localApp, "Programs", "OpenCode", "resources", "opencode-cli.exe"),
			filepath.Join(localApp, "Programs", "OpenCode", "OpenCode.exe"),
			filepath.Join(localApp, "OpenCode", "OpenCode.exe"),
			"/Applications/OpenCode.app",
		)
		if deskBin != "" {
			ver := ""
			if strings.Contains(strings.ToLower(deskBin), "opencode-cli") {
				_, ver = detectBinary(deskBin)
			}
			desktop = RuntimeInfo{Available: true, BinaryPath: deskBin, Version: NormalizeSemver(ver)}
		}
	case "workbuddy":
		if p, v := detectBinary("codebuddy", "codebuddy.cmd", "codebuddy.exe", "workbuddy", "workbuddy.cmd"); p != "" {
			cli = RuntimeInfo{Available: true, BinaryPath: p, Version: NormalizeSemver(v)}
		} else if runtime.GOOS == "windows" {
			for _, cand := range []string{
				filepath.Join(appData, "npm", "codebuddy.cmd"),
				filepath.Join(appData, "npm", "codebuddy.exe"),
			} {
				if fileExists(cand) {
					bin, ver := detectBinary(cand)
					if bin == "" {
						bin = cand
					}
					cli = RuntimeInfo{Available: true, BinaryPath: bin, Version: NormalizeSemver(ver)}
					break
				}
			}
		}
		deskPath := firstExistingPath(
			filepath.Join(`D:\app_install\Tencent\WorkBuddyAI`, "resources", "app.asar.unpacked", "cli", "dist", "codebuddy-lite-wb.mjs"),
			filepath.Join(`C:\Program Files\Tencent\WorkBuddyAI`, "resources", "app.asar.unpacked", "cli", "dist", "codebuddy-lite-wb.mjs"),
			filepath.Join(localApp, "Programs", "WorkBuddyAI", "resources", "app.asar.unpacked", "cli", "dist", "codebuddy-lite-wb.mjs"),
			filepath.Join(localApp, "Programs", "Tencent", "WorkBuddyAI", "resources", "app.asar.unpacked", "cli", "dist", "codebuddy-lite-wb.mjs"),
			filepath.Join(localApp, "Programs", "WorkBuddy", "WorkBuddy.exe"),
			filepath.Join(localApp, "WorkBuddy", "WorkBuddy.exe"),
			filepath.Join(progFiles, "WorkBuddy", "WorkBuddy.exe"),
			"/Applications/WorkBuddy.app",
			filepath.Join(home, ".workbuddy"),
		)
		if deskPath != "" {
			ver := ""
			if strings.Contains(strings.ToLower(info.BinaryPath), "codebuddy-lite-wb.mjs") {
				ver = NormalizeSemver(info.Version)
			}
			desktop = RuntimeInfo{Available: true, BinaryPath: deskPath, Version: ver}
		}
	case "claude":
		if info.BinaryPath != "" {
			cli = RuntimeInfo{Available: true, BinaryPath: info.BinaryPath, Version: NormalizeSemver(info.Version)}
		}
		deskPath := firstExistingPath(
			filepath.Join(localApp, "AnthropicClaude", "claude.exe"),
			filepath.Join(localApp, "Programs", "claude-desktop", "Claude.exe"),
			"/Applications/Claude.app",
		)
		if deskPath != "" {
			desktop = RuntimeInfo{Available: true, BinaryPath: deskPath}
		}
	default:
		if info.Available || info.BinaryPath != "" {
			cli = RuntimeInfo{Available: true, BinaryPath: info.BinaryPath, Version: NormalizeSemver(info.Version)}
		}
	}

	if pref.DesktopBinaryPath != "" && fileExists(pref.DesktopBinaryPath) {
		desktop.Available = true
		desktop.BinaryPath = pref.DesktopBinaryPath
		if v := NormalizeSemver(probeCustomBinaryVersion(pref.DesktopBinaryPath)); v != "" {
			desktop.Version = v
		}
	}
	if pref.CLIBinaryPath != "" && fileExists(pref.CLIBinaryPath) {
		cli.Available = true
		cli.BinaryPath = pref.CLIBinaryPath
		if v := NormalizeSemver(probeCustomBinaryVersion(pref.CLIBinaryPath)); v != "" {
			cli.Version = v
		}
	}
	return desktop, cli
}

func isRunnableRuntime(id, form string, rt RuntimeInfo) bool {
	if !rt.Available || strings.TrimSpace(rt.BinaryPath) == "" {
		return false
	}
	st, err := os.Stat(rt.BinaryPath)
	if err != nil || st.IsDir() {
		return false
	}
	low := strings.ToLower(rt.BinaryPath)
	if strings.HasSuffix(low, ".app") || strings.HasSuffix(low, ".db") || strings.HasSuffix(low, ".mjs") {
		return false
	}
	if form == "desktop" {
		switch strings.ToLower(strings.TrimSpace(id)) {
		case "antigravity", "claude", "workbuddy":
			return false
		case "opencode":
			return strings.Contains(low, "opencode-cli")
		}
	}
	return true
}

// selectActiveRuntime picks the primary executable runtime according to originForm (for resume)
// or preferredRuntime (for new sessions), falling back gracefully when only one form is executable.
func selectActiveRuntime(id, originForm, preferred string, desktop, cli RuntimeInfo) (bin, ver, chosen string) {
	want := NormalizePreferredRuntime(originForm)
	if want == "" {
		want = NormalizePreferredRuntime(preferred)
	}
	deskOK := isRunnableRuntime(id, "desktop", desktop)
	cliOK := isRunnableRuntime(id, "cli", cli)
	switch want {
	case "desktop":
		if deskOK {
			return desktop.BinaryPath, desktop.Version, "desktop"
		}
		if cliOK {
			return cli.BinaryPath, cli.Version, "cli"
		}
	case "cli":
		if cliOK {
			return cli.BinaryPath, cli.Version, "cli"
		}
		if deskOK {
			return desktop.BinaryPath, desktop.Version, "desktop"
		}
	default:
		if cliOK && deskOK {
			if isNewerCodexVersion(desktop.Version, cli.Version) {
				return desktop.BinaryPath, desktop.Version, "desktop"
			}
			return cli.BinaryPath, cli.Version, "cli"
		}
		if cliOK {
			return cli.BinaryPath, cli.Version, "cli"
		}
		if deskOK {
			return desktop.BinaryPath, desktop.Version, "desktop"
		}
	}
	return "", "", ""
}

// SessionOrigin pins a creation request to a real history source. In
// particular, the Antigravity CLI is also the transport for desktop data.
func SessionOrigin(info ProviderInfo, requested string) (string, error) {
	want := NormalizePreferredRuntime(requested)
	if strings.TrimSpace(requested) != "" && want == "" {
		return "", fmt.Errorf("无效的会话来源，请选择桌面端或 CLI")
	}
	pref := GetProviderPref(info.ID)
	if pref.Disabled || info.Disabled {
		return "", fmt.Errorf("智能体已停用，请重新选择")
	}
	desktop, cli := info.DesktopRuntime, info.CLIRuntime
	if !desktop.Available && !cli.Available {
		desktop, cli = detectProviderRuntimes(info.ID, info, pref)
	}
	deskOK := desktop.Available || info.HasDesktop
	cliOK := cli.Available || info.HasCLI
	if !info.Available && !isRunnableRuntime(info.ID, "cli", cli) && !isRunnableRuntime(info.ID, "desktop", desktop) && !fileExists(pref.BinaryPath) {
		if want == "" {
			// Studio can save an offline draft. Its first turn still has to
			// acquire a real runtime and pin the origin before execution.
			return "", nil
		}
		return "", fmt.Errorf("智能体 %s 尚未在本机就绪", info.ID)
	}
	if want != "" {
		if (want == "desktop" && !deskOK) || (want == "cli" && !cliOK) {
			return "", fmt.Errorf("所选 %s 来源不可用，请刷新后重新选择", want)
		}
		return want, nil
	}
	preferred := NormalizePreferredRuntime(pref.PreferredRuntime)
	if (preferred == "desktop" && deskOK) || (preferred == "cli" && cliOK) {
		return preferred, nil
	}
	if info.ID == "antigravity" && deskOK {
		return "desktop", nil
	}
	if _, _, chosen := selectActiveRuntime(info.ID, "", "", desktop, cli); chosen != "" {
		return chosen, nil
	}
	if cliOK {
		return "cli", nil
	}
	if deskOK {
		return "desktop", nil
	}
	return "", nil
}

// resolveProviderExecBinary chooses the concrete binary to invoke for a provider turn or daemon start.
func resolveProviderExecBinary(id string, info ProviderInfo, originForm string) string {
	pref := GetProviderPref(id)
	desktop, cli := detectProviderRuntimes(id, info, pref)
	if bin, _, _ := selectActiveRuntime(id, originForm, pref.PreferredRuntime, desktop, cli); bin != "" {
		return bin
	}
	if pref.BinaryPath != "" && fileExists(pref.BinaryPath) {
		return pref.BinaryPath
	}
	return info.BinaryPath
}

// resolveAntigravityAppDataDir determines which Antigravity app-data-dir to attach to.
// Desktop IDE sessions map to "antigravity"; CLI sessions map to "antigravity-cli".
func resolveAntigravityAppDataDir(originForm, preferredRuntime string) string {
	switch NormalizePreferredRuntime(originForm) {
	case "cli":
		return "antigravity-cli"
	case "desktop":
		return "antigravity"
	}
	if NormalizePreferredRuntime(preferredRuntime) == "cli" {
		return "antigravity-cli"
	}
	return "antigravity"
}
