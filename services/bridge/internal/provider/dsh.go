package provider

import (
	"context"
	"fmt"
	"os"
	"strings"
)

// DshProvider integrates DeepSeek Harness (dsh) over its native persistent
// Agent Client Protocol (dsh --profile acp).
type DshProvider struct{}

func NewDshProvider() *DshProvider { return &DshProvider{} }

func (d *DshProvider) ID() string { return "dsh" }

func (d *DshProvider) detect() (string, string) {
	if p, v := detectBinary("dsh", "dsh.cmd", "dsh.exe"); p != "" {
		return p, v
	}
	for _, p := range detectDshDesktopPaths() {
		if p == "" {
			continue
		}
		if _, err := os.Stat(p); err == nil {
			if bin, ver := detectBinary(p); bin != "" {
				return bin, ver
			}
			return p, ""
		}
	}
	return "", ""
}

func (d *DshProvider) Info() ProviderInfo {
	bin, ver := d.detect()
	efforts := []string{"off", "low", "high", "max"}
	return ProviderInfo{
		ID:          "dsh",
		Name:        "DeepSeek Harness (dsh)",
		Available:   bin != "",
		BinaryPath:  bin,
		Version:     ver,
		Description: "DeepSeek Harness 原生常驻 ACP 协议（dsh --profile acp，无缝续聊桌面会话）",
		Models: []ModelOption{
			{
				ID:               "deepseek-flash",
				Name:             "DeepSeek-V4.1-Flash",
				ReasoningLevels:  efforts,
				DefaultReasoning: "high",
			},
			{
				ID:               "deepseek-v4-pro",
				Name:             "DeepSeek-V4-Pro",
				ReasoningLevels:  efforts,
				DefaultReasoning: "high",
			},
			{
				ID:               "deepseek-v4-flash",
				Name:             "deepseek-v4-flash",
				ReasoningLevels:  efforts,
				DefaultReasoning: "high",
			},
		},
	}
}

func syncDshHostAccount() bool {
	home, _ := os.UserHomeDir()
	hasKey := strings.TrimSpace(os.Getenv("DEEPSEEK_API_KEY")) != ""
	return syncDshWebAccountToACP(home, hasKey)
}

func (d *DshProvider) RunTurn(
	ctx context.Context,
	req TurnRequest,
	emit func(StreamEvent),
) (TurnResult, error) {
	bin := resolveProviderExecBinary(d.ID(), d.Info(), req.OriginForm)
	if bin == "" {
		return TurnResult{}, fmt.Errorf("未检测到 DeepSeek Harness (dsh)，请先安装 DeepSeek Harness 桌面端或 dsh CLI")
	}
	if syncDshHostAccount() {
		// Patch updated after a fresh `dsh --profile web` login: restart idle/stale ACP daemon so it picks up the new route.
		stopACPClientByProvider("dsh")
	}
	req.ReasoningEffort = normalizeDshEffort(req.ReasoningEffort)
	res, err := getDshACPClient(bin).runTurn(ctx, req, emit)
	if err != nil {
		return res, formatDshError(err)
	}
	return res, nil
}

func normalizeDshEffort(raw string) string {
	switch strings.ToLower(strings.TrimSpace(raw)) {
	case "off", "none":
		return "off"
	case "low":
		return "low"
	case "medium", "high":
		return "high"
	case "xhigh", "max":
		return "max"
	default:
		return ""
	}
}
