package provider

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strings"
)

// CustomACPAgentConfig defines a user-registered standard ACP agent loaded from
// ~/.meshdesk/acp-agents.json so any ACP CLI (opencode, claude-code-acp, etc.)
// can be plugged into the unified process pool without modifying code.
type CustomACPAgentConfig struct {
	ID             string   `json:"id"`
	Name           string   `json:"name"`
	Command        string   `json:"command"`
	Args           []string `json:"args"`
	EffortConfigID string   `json:"effortConfigId,omitempty"`
	Description    string   `json:"description,omitempty"`
}

var validCustomIDRe = regexp.MustCompile(`^[a-z0-9][a-z0-9_-]{1,31}$`)

func ValidateCustomACPAgent(cfg CustomACPAgentConfig) (CustomACPAgentConfig, error) {
	cfg.ID = strings.ToLower(strings.TrimSpace(cfg.ID))
	cfg.Name = strings.TrimSpace(cfg.Name)
	cfg.Command = strings.TrimSpace(cfg.Command)
	if !validCustomIDRe.MatchString(cfg.ID) {
		return cfg, fmt.Errorf("id 必须为 2~32 位小写字母、数字、- 或 _")
	}
	switch cfg.ID {
	case "antigravity", "codex", "dsh", "claude", "workbuddy":
		return cfg, fmt.Errorf("id %q 为内置保留名称", cfg.ID)
	}
	if cfg.Command == "" {
		return cfg, fmt.Errorf("command 不能为空")
	}
	if cfg.Name == "" {
		cfg.Name = cfg.ID
	}
	return cfg, nil
}

type CustomACPProvider struct {
	cfg CustomACPAgentConfig
}

func NewCustomACPProvider(cfg CustomACPAgentConfig) *CustomACPProvider {
	return &CustomACPProvider{cfg: cfg}
}

func (p *CustomACPProvider) ID() string { return p.cfg.ID }

func (p *CustomACPProvider) Config() CustomACPAgentConfig { return p.cfg }

func (p *CustomACPProvider) detect() (string, string) {
	if _, err := os.Stat(p.cfg.Command); err == nil {
		if bin, ver := detectBinary(p.cfg.Command); bin != "" {
			return bin, ver
		}
		return p.cfg.Command, ""
	}
	return detectBinary(p.cfg.Command)
}

func (p *CustomACPProvider) ACPClient() (*agyACPClient, error) {
	bin, _ := p.detect()
	if bin == "" {
		return nil, fmt.Errorf("未找到自定义 ACP 命令: %s", p.cfg.Command)
	}
	effID := p.cfg.EffortConfigID
	if effID == "" {
		effID = "thought_level"
	}
	return getACPClient(acpClientSpec{
		Key:            "custom:" + p.cfg.ID + "|" + bin + "|" + strings.Join(p.cfg.Args, " "),
		ProviderID:     p.cfg.ID,
		DisplayName:    p.cfg.Name,
		Bin:            bin,
		Args:           p.cfg.Args,
		EffortConfigID: effID,
	}), nil
}

func (p *CustomACPProvider) Info() ProviderInfo {
	bin, ver := p.detect()
	desc := p.cfg.Description
	if desc == "" {
		desc = fmt.Sprintf("自定义标准 ACP Agent (%s %s)", p.cfg.Command, strings.Join(p.cfg.Args, " "))
	}
	return ProviderInfo{
		ID:          p.cfg.ID,
		Name:        p.cfg.Name,
		Available:   bin != "",
		Protocol:    "acp",
		Custom:      true,
		BinaryPath:  bin,
		Version:     ver,
		Description: strings.TrimSpace(desc),
		Models:      []ModelOption{{ID: "default", Name: p.cfg.Name + " Default"}},
	}
}

func (p *CustomACPProvider) RunTurn(
	ctx context.Context,
	req TurnRequest,
	emit func(StreamEvent),
) (TurnResult, error) {
	c, err := p.ACPClient()
	if err != nil {
		return TurnResult{}, err
	}
	return c.runTurn(ctx, req, emit)
}

func LoadCustomACPAgentsFile(path string) []CustomACPAgentConfig {
	raw, err := os.ReadFile(path)
	if err != nil {
		return nil
	}
	var list []CustomACPAgentConfig
	if json.Unmarshal(raw, &list) != nil {
		return nil
	}
	out := make([]CustomACPAgentConfig, 0, len(list))
	for _, item := range list {
		if valid, err := ValidateCustomACPAgent(item); err == nil {
			out = append(out, valid)
		}
	}
	return out
}

func SaveCustomACPAgentsFile(path string, list []CustomACPAgentConfig) error {
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return err
	}
	raw, err := json.MarshalIndent(list, "", "  ")
	if err != nil {
		return err
	}
	return os.WriteFile(path, raw, 0o600)
}
