package provider

import "strings"

// InstallSpec describes safe, whitelisted install/update metadata for a built-in provider.
type InstallSpec struct {
	ID              string `json:"id"`
	InstallMethod   string `json:"installMethod"` // "npm" | "script" | "website"
	PackageName     string `json:"packageName,omitempty"`
	Homepage        string `json:"homepage,omitempty"`
	InstallHint     string `json:"installHint,omitempty"`
	LoginHint       string `json:"loginHint,omitempty"`
	DesktopWingetID string `json:"desktopWingetId,omitempty"`
	DesktopFeedURL  string `json:"desktopFeedUrl,omitempty"`
}

// VersionCheckResult reports installed vs upstream version for one provider.
type VersionCheckResult struct {
	ID               string `json:"id"`
	PackageName      string `json:"packageName,omitempty"`
	InstalledVersion string `json:"installedVersion,omitempty"`
	LatestVersion    string `json:"latestVersion,omitempty"`
	HasUpdate        bool   `json:"hasUpdate"`
	Error            string `json:"error,omitempty"`
}

// EnvToolStatus reports availability of a host prerequisite CLI tool.
type EnvToolStatus struct {
	Available bool   `json:"available"`
	Path      string `json:"path,omitempty"`
	Version   string `json:"version,omitempty"`
}

// HostEnvStatus summarizes host prerequisites needed for one-click CLI installs.
type HostEnvStatus struct {
	OS         string                   `json:"os"`
	RuntimeDir string                   `json:"runtimeDir"`
	Tools      map[string]EnvToolStatus `json:"tools"`
}

var builtinInstallSpecs = map[string]InstallSpec{
	"codex": {
		ID:              "codex",
		InstallMethod:   "npm",
		PackageName:     "@openai/codex",
		Homepage:        "https://chatgpt.com/download",
		InstallHint:     "npm install -g @openai/codex@latest",
		LoginHint:       "codex login",
		DesktopWingetID: "OpenAI.ChatGPT",
	},
	"claude": {
		ID:              "claude",
		InstallMethod:   "npm",
		PackageName:     "@anthropic-ai/claude-code",
		Homepage:        "https://claude.ai/download",
		InstallHint:     "npm install -g @anthropic-ai/claude-code@latest",
		LoginHint:       "claude",
		DesktopWingetID: "Anthropic.Claude",
	},
	"opencode": {
		ID:              "opencode",
		InstallMethod:   "npm",
		PackageName:     "opencode-ai",
		Homepage:        "https://opencode.ai/download",
		InstallHint:     "npm install -g opencode-ai@latest",
		LoginHint:       "opencode",
		DesktopWingetID: "Anomaly.OpenCode.Desktop",
	},
	"antigravity": {
		ID:              "antigravity",
		InstallMethod:   "script",
		Homepage:        "https://antigravity.google/download",
		InstallHint:     "irm https://antigravity.google/cli/install.ps1 | iex",
		LoginHint:       "agy",
		DesktopWingetID: "Google.Antigravity",
	},
	"dsh": {
		ID:             "dsh",
		InstallMethod:  "npm",
		PackageName:    "@deepseek-ai/dsh",
		Homepage:       "https://download.deepseek.com/",
		InstallHint:    "npm install -g @deepseek-ai/dsh@latest",
		LoginHint:      "dsh --profile web",
		DesktopFeedURL: "https://download.deepseek.com/dsh-desk/feeds/win-x64/stable.yml",
	},
	"workbuddy": {
		ID:              "workbuddy",
		InstallMethod:   "npm",
		PackageName:     "@tencent-ai/codebuddy-code",
		Homepage:        "https://www.codebuddy.cn/work",
		InstallHint:     "npm install -g @tencent-ai/codebuddy-code@latest",
		LoginHint:       "codebuddy",
		DesktopWingetID: "Tencent.WorkBuddy",
	},
}

// LookupInstallSpec returns whitelisted install/update metadata for a built-in provider.
func LookupInstallSpec(id string) (InstallSpec, bool) {
	spec, ok := builtinInstallSpecs[strings.ToLower(strings.TrimSpace(id))]
	return spec, ok
}
