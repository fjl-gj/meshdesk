package provider

import "strings"

// InstallSpec describes safe, whitelisted install/update metadata for a built-in provider.
type InstallSpec struct {
	ID            string `json:"id"`
	InstallMethod string `json:"installMethod"` // "npm" | "website"
	PackageName   string `json:"packageName,omitempty"`
	Homepage      string `json:"homepage,omitempty"`
	InstallHint   string `json:"installHint,omitempty"`
	LoginHint     string `json:"loginHint,omitempty"`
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
		ID:            "codex",
		InstallMethod: "npm",
		PackageName:   "@openai/codex",
		Homepage:      "https://developers.openai.com/codex/cli",
		InstallHint:   "npm install -g @openai/codex@latest",
		LoginHint:     "codex login",
	},
	"claude": {
		ID:            "claude",
		InstallMethod: "npm",
		PackageName:   "@anthropic-ai/claude-code",
		Homepage:      "https://docs.anthropic.com/en/docs/claude-code",
		InstallHint:   "npm install -g @anthropic-ai/claude-code@latest",
		LoginHint:     "claude",
	},
	"opencode": {
		ID:            "opencode",
		InstallMethod: "npm",
		PackageName:   "opencode-ai",
		Homepage:      "https://opencode.ai",
		InstallHint:   "npm install -g opencode-ai@latest",
		LoginHint:     "opencode",
	},
	"antigravity": {
		ID:            "antigravity",
		InstallMethod: "script",
		Homepage:      "https://antigravity.google",
		InstallHint:   "irm https://antigravity.google/cli/install.ps1 | iex",
		LoginHint:     "agy",
	},
	"dsh": {
		ID:            "dsh",
		InstallMethod: "npm",
		PackageName:   "@deepseek-ai/dsh",
		Homepage:      "https://www.deepseek.com",
		InstallHint:   "npm install -g @deepseek-ai/dsh@latest",
		LoginHint:     "dsh",
	},
	"workbuddy": {
		ID:            "workbuddy",
		InstallMethod: "npm",
		PackageName:   "@tencent-ai/codebuddy-code",
		Homepage:      "https://www.codebuddy.ai",
		InstallHint:   "npm install -g @tencent-ai/codebuddy-code@latest",
		LoginHint:     "codebuddy",
	},
}

// LookupInstallSpec returns whitelisted install/update metadata for a built-in provider.
func LookupInstallSpec(id string) (InstallSpec, bool) {
	spec, ok := builtinInstallSpecs[strings.ToLower(strings.TrimSpace(id))]
	return spec, ok
}
