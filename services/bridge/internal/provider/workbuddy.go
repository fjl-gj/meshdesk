package provider

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
)

// WorkBuddyProvider integrates Tencent WorkBuddy / CodeBuddy Code CLI via
// standard Agent Client Protocol (codebuddy --acp).
type WorkBuddyProvider struct{}

func NewWorkBuddyProvider() *WorkBuddyProvider { return &WorkBuddyProvider{} }

func (w *WorkBuddyProvider) ID() string { return "workbuddy" }

func (w *WorkBuddyProvider) detect() (string, string) {
	if p, v := detectBinary("codebuddy", "codebuddy.cmd", "codebuddy.exe", "workbuddy", "workbuddy.cmd"); p != "" {
		return p, v
	}
	var cands []string
	home, _ := os.UserHomeDir()
	if runtime.GOOS == "windows" {
		appData := os.Getenv("APPDATA")
		cands = append(cands,
			filepath.Join(appData, "npm", "codebuddy.cmd"),
			filepath.Join(appData, "npm", "codebuddy.exe"),
			filepath.Join(home, ".workbuddy", "binaries", "node", "versions", "current", "codebuddy.cmd"),
		)
	} else {
		cands = append(cands,
			filepath.Join(home, ".npm-global", "bin", "codebuddy"),
			filepath.Join(home, ".local", "bin", "codebuddy"),
			"/opt/homebrew/bin/codebuddy",
			"/usr/local/bin/codebuddy",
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

func (w *WorkBuddyProvider) ACPClient() (*agyACPClient, error) {
	bin, _ := w.detect()
	if bin == "" {
		return nil, fmt.Errorf("未检测到 codebuddy / workbuddy CLI，请先安装: npm i -g @tencent-ai/codebuddy-code")
	}
	return getACPClient(acpClientSpec{
		Key:            "workbuddy|" + bin,
		ProviderID:     "workbuddy",
		DisplayName:    "WorkBuddy",
		Bin:            bin,
		Args:           []string{"--acp"},
		EffortConfigID: "reasoning_effort",
	}), nil
}

func (w *WorkBuddyProvider) Info() ProviderInfo {
	bin, ver := w.detect()
	return ProviderInfo{
		ID:          "workbuddy",
		Name:        "WorkBuddy (CodeBuddy ACP)",
		Available:   bin != "",
		Protocol:    "acp",
		BinaryPath:  bin,
		Version:     ver,
		Description: "腾讯 WorkBuddy / CodeBuddy 原生常驻 ACP 协议（codebuddy --acp + ~/.workbuddy 历史会话）",
		Models: []ModelOption{
			{ID: "default", Name: "WorkBuddy Default"},
		},
	}
}

func (w *WorkBuddyProvider) RunTurn(
	ctx context.Context,
	req TurnRequest,
	emit func(StreamEvent),
) (TurnResult, error) {
	c, err := w.ACPClient()
	if err != nil {
		return TurnResult{}, err
	}
	return c.runTurn(ctx, req, emit)
}
