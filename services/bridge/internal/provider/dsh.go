package provider

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strings"
)

// DshProvider integrates DeepSeek Harness (dsh / @deepseek-ai/dsh).
type DshProvider struct{}

func NewDshProvider() *DshProvider { return &DshProvider{} }

func (d *DshProvider) ID() string { return "dsh" }

func (d *DshProvider) detect() (string, string) {
	if p, v := detectBinary("dsh", "dsh.cmd", "dsh.exe"); p != "" {
		return p, v
	}
	var cands []string
	if runtime.GOOS == "windows" {
		appData := os.Getenv("APPDATA")
		cands = append(cands,
			filepath.Join(appData, "npm", "dsh.cmd"),
			filepath.Join(appData, "npm", "dsh.exe"),
			`D:\sys_install\dsh\dsh.exe`,
		)
	} else {
		home, _ := os.UserHomeDir()
		cands = append(cands, filepath.Join(home, ".npm-global", "bin", "dsh"), "/usr/local/bin/dsh")
	}
	for _, p := range cands {
		if p != "" {
			if _, err := os.Stat(p); err == nil {
				return detectBinary(p)
			}
		}
	}
	return "", ""
}

func (d *DshProvider) Info() ProviderInfo {
	bin, ver := d.detect()
	return ProviderInfo{
		ID:          "dsh",
		Name:        "DeepSeek (dsh)",
		Available:   bin != "",
		BinaryPath:  bin,
		Version:     ver,
		Description: "DeepSeek Harness CLI (npm i -g @deepseek-ai/dsh)",
		Models: []ModelOption{
			{ID: "deepseek-chat", Name: "DeepSeek Chat"},
			{ID: "deepseek-reasoner", Name: "DeepSeek Reasoner"},
		},
	}
}

func (d *DshProvider) RunTurn(
	ctx context.Context,
	req TurnRequest,
	emit func(StreamEvent),
) (TurnResult, error) {
	bin, _ := d.detect()
	if bin == "" {
		return TurnResult{}, fmt.Errorf("未检测到 dsh CLI，请先安装: npm i -g @deepseek-ai/dsh")
	}
	args := []string{"--profile", "headless"}
	if m := strings.TrimSpace(req.Model); m != "" {
		args = append(args, "--model", m)
	}
	args = append(args, req.Prompt)
	emit(StreamEvent{Type: "status", Text: "正在运行 DeepSeek Harness (dsh)..."})
	var sb strings.Builder
	err := runStreamLines(ctx, bin, args, req.Workdir, func(line string) {
		sb.WriteString(line)
		sb.WriteByte('\n')
		emit(StreamEvent{Type: "delta", Text: line + "\n"})
	})
	return TurnResult{AssistantText: strings.TrimSpace(sb.String())}, err
}
