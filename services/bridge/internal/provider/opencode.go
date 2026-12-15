package provider

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
)

// OpenCodeProvider integrates OpenCode CLI / Desktop over standard ACP (`opencode acp`).
type OpenCodeProvider struct{}

func NewOpenCodeProvider() *OpenCodeProvider { return &OpenCodeProvider{} }

func (o *OpenCodeProvider) ID() string { return "opencode" }

func (o *OpenCodeProvider) detect() (string, string) {
	if p, v := detectBinary("opencode", "opencode.cmd", "opencode.exe", "opencode-cli.exe"); p != "" {
		return p, v
	}
	var cands []string
	home, _ := os.UserHomeDir()
	if runtime.GOOS == "windows" {
		localApp := os.Getenv("LOCALAPPDATA")
		cands = append(cands,
			filepath.Join(localApp, "Programs", "@opencode-aidesktop", "resources", "opencode-cli.exe"),
			filepath.Join(localApp, "Programs", "OpenCode", "resources", "opencode-cli.exe"),
			filepath.Join(home, ".opencode", "bin", "opencode.exe"),
		)
	} else {
		cands = append(cands,
			filepath.Join(home, ".opencode", "bin", "opencode"),
			filepath.Join(home, ".local", "bin", "opencode"),
			"/opt/homebrew/bin/opencode",
			"/usr/local/bin/opencode",
		)
	}
	for _, p := range cands {
		if p != "" {
			if _, err := os.Stat(p); err == nil {
				if bin, ver := detectBinary(p); bin != "" {
					return bin, ver
				}
				return p, ""
			}
		}
	}
	return "", ""
}

func (o *OpenCodeProvider) acpClientFor(originForm string) (*agyACPClient, error) {
	bin := resolveProviderExecBinary(o.ID(), o.Info(), originForm)
	if bin == "" {
		return nil, fmt.Errorf("未检测到 OpenCode CLI，请先安装 OpenCode Desktop 或 opencode CLI")
	}
	return getACPClient(acpClientSpec{
		Key:            "opencode|" + bin,
		ProviderID:     "opencode",
		DisplayName:    "OpenCode",
		Bin:            bin,
		Args:           []string{"acp", "--pure"},
		EffortConfigID: "reasoning_effort",
	}), nil
}

func (o *OpenCodeProvider) ACPClient() (*agyACPClient, error) {
	return o.acpClientFor("")
}

func (o *OpenCodeProvider) Info() ProviderInfo {
	bin, ver := o.detect()
	return ProviderInfo{
		ID:          "opencode",
		Name:        "OpenCode (ACP)",
		Available:   bin != "",
		Protocol:    "acp",
		BinaryPath:  bin,
		Version:     ver,
		Description: "OpenCode 原生常驻 ACP 协议（opencode acp）",
		Models: []ModelOption{
			{ID: "default", Name: "OpenCode Default"},
		},
	}
}

func (o *OpenCodeProvider) RunTurn(
	ctx context.Context,
	req TurnRequest,
	emit func(StreamEvent),
) (TurnResult, error) {
	c, err := o.acpClientFor(req.OriginForm)
	if err != nil {
		return TurnResult{}, err
	}
	return c.runTurn(ctx, req, emit)
}
