package provider

import "context"

type ModelOption struct {
	ID               string   `json:"id"`
	Name             string   `json:"name"`
	ReasoningLevels  []string `json:"reasoningLevels,omitempty"`
	DefaultReasoning string   `json:"defaultReasoning,omitempty"`
}

// RuntimeInfo describes one detected runtime form (Desktop or CLI) for a provider.
type RuntimeInfo struct {
	Available  bool   `json:"available"`
	BinaryPath string `json:"binaryPath,omitempty"`
	Version    string `json:"version,omitempty"`
}

// ProviderInfo describes an installed or available local AI coding agent.
type ProviderInfo struct {
	ID                 string        `json:"id"`
	Name               string        `json:"name"`
	Available          bool          `json:"available"`
	Running            bool          `json:"running,omitempty"`
	PID                int           `json:"pid,omitempty"`
	Protocol           string        `json:"protocol,omitempty"`
	Custom             bool          `json:"custom,omitempty"`
	BinaryPath         string        `json:"binaryPath,omitempty"`
	Version            string        `json:"version,omitempty"`
	CleanVersion       string        `json:"cleanVersion,omitempty"`
	HasCLI             bool          `json:"hasCli,omitempty"`
	HasDesktop         bool          `json:"hasDesktop,omitempty"`
	DesktopRuntime     RuntimeInfo   `json:"desktopRuntime,omitempty"`
	CLIRuntime         RuntimeInfo   `json:"cliRuntime,omitempty"`
	PreferredRuntime   string        `json:"preferredRuntime,omitempty"` // "" (auto) | "desktop" | "cli"
	DesktopBinaryPath  string        `json:"desktopBinaryPath,omitempty"`
	CLIBinaryPath      string        `json:"cliBinaryPath,omitempty"`
	DesktopInstallable bool          `json:"desktopInstallable,omitempty"`
	InstallMethod      string        `json:"installMethod,omitempty"` // "npm" | "script" | "website"
	PackageName        string        `json:"packageName,omitempty"`
	Homepage           string        `json:"homepage,omitempty"`
	InstallHint        string        `json:"installHint,omitempty"`
	LoginHint          string        `json:"loginHint,omitempty"`
	Description        string        `json:"description"`
	Models             []ModelOption `json:"models,omitempty"`
	Disabled           bool          `json:"disabled,omitempty"`
	CustomBinaryPath   string        `json:"customBinaryPath,omitempty"`
	CustomModels       []string      `json:"customModels,omitempty"`
	DefaultModel       string        `json:"defaultModel,omitempty"`
}

// StreamEvent is emitted over SSE while an agent executes a turn.
type StreamEvent struct {
	Seq             uint64 `json:"seq,omitempty"`
	Through         uint64 `json:"through,omitempty"` // inclusive end when adjacent chunks are combined
	RunID           string `json:"runId,omitempty"`
	Outcome         string `json:"outcome,omitempty"`
	Type            string `json:"type"` // status | thought | delta | tool | session | done | error
	Text            string `json:"text,omitempty"`
	ToolName        string `json:"toolName,omitempty"`
	RemoteSessionID string `json:"remoteSessionId,omitempty"`
}

// TurnRequest holds the parameters for one user prompt turn.
type TurnRequest struct {
	Prompt          string
	Workdir         string
	RemoteSessionID string
	OriginForm      string // "" | "desktop" | "cli"
	Model           string
	ReasoningEffort string
	PermissionMode  string          // readonly | supervised | auto_edits | full_access
	Approve         ApprovalHandler // belongs to this turn, never another thread or host
}

// TurnResult summarizes the completed turn.
type TurnResult struct {
	AssistantText   string
	RemoteSessionID string
	// Only set for an unconfirmed stop. The provider closes this signal once
	// the exact turn has terminated or its original process has exited.
	StopDone <-chan struct{} `json:"-"`
}

// ApprovalPrompt describes a high-risk tool/command awaiting human decision.
type ApprovalPrompt struct {
	SessionID  string
	ProviderID string
	Title      string
	Reason     string
	Command    string
	RiskLevel  string
}

// ApprovalHandler blocks until a human approves (true) or rejects (false).
type ApprovalHandler func(ctx context.Context, req ApprovalPrompt) (bool, error)

// AgentProvider is the unified plugin interface for local coding agents.
type AgentProvider interface {
	ID() string
	Info() ProviderInfo
	RunTurn(ctx context.Context, req TurnRequest, emit func(StreamEvent)) (TurnResult, error)
}
