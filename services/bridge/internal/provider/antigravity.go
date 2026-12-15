package provider

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

type AntigravityProvider struct{}

func NewAntigravityProvider() *AntigravityProvider { return &AntigravityProvider{} }

func (p *AntigravityProvider) ID() string { return "antigravity" }

func (p *AntigravityProvider) Info() ProviderInfo {
	bin, ver := detectBinary("agy", "agy.exe")
	if bin == "" {
		localApp := os.Getenv("LOCALAPPDATA")
		home, _ := os.UserHomeDir()
		fallbacks := []string{
			filepath.Join(localApp, "agy", "bin", "agy.exe"),
			filepath.Join(home, ".local", "bin", "agy"),
			`D:\sys_install\agy\agy.exe`,
			`D:\sys_install\agy\bin\agy.exe`,
		}
		for _, cand := range fallbacks {
			if _, err := os.Stat(cand); err == nil {
				bin, ver = detectBinary(cand)
				break
			}
		}
	}
	return ProviderInfo{
		ID:          p.ID(),
		Name:        "Antigravity",
		Available:   bin != "",
		BinaryPath:  bin,
		Version:     ver,
		Description: "桌面历史会话已支持同步；安装 agy CLI 可启用远程派活与续聊",
		Models:      fetchAntigravityModels(bin),
	}
}

func (p *AntigravityProvider) RunTurn(
	ctx context.Context,
	req TurnRequest,
	emit func(StreamEvent),
) (TurnResult, error) {
	info := p.Info()
	bin := resolveProviderExecBinary(p.ID(), info, req.OriginForm)
	if bin == "" {
		return TurnResult{}, fmt.Errorf("未检测到 agy CLI，请在电脑端安装 Antigravity CLI 后重试")
	}

	appDataDir := resolveAntigravityAppDataDir(req.OriginForm, GetProviderPref(p.ID()).PreferredRuntime)
	if strings.EqualFold(strings.TrimSpace(req.PermissionMode), "readonly") {
		roClient := getAgyReadonlyACPClient(bin, appDataDir)
		return roClient.runTurn(ctx, req, emit)
	}

	primary := getAgyACPClient(bin, appDataDir)
	res, err := primary.runTurn(ctx, req, emit)
	// Only fall back across app-data-dir for legacy untagged sessions (OriginForm == "").
	if err != nil && strings.TrimSpace(req.OriginForm) == "" && strings.TrimSpace(req.RemoteSessionID) != "" && isTrajectoryNotFound(err) {
		altDir := "antigravity-cli"
		if appDataDir == "antigravity-cli" {
			altDir = "antigravity"
		}
		return getAgyACPClient(bin, altDir).runTurn(ctx, req, emit)
	}
	return res, err
}

func isTrajectoryNotFound(err error) bool {
	if err == nil {
		return false
	}
	msg := strings.ToLower(err.Error())
	return strings.Contains(msg, "trajectory not found") ||
		strings.Contains(msg, "not_found") ||
		strings.Contains(msg, "not found")
}

func firstNonEmpty(m map[string]any, keys ...string) string {
	for _, k := range keys {
		if v, ok := m[k].(string); ok && strings.TrimSpace(v) != "" {
			return v
		}
	}
	return ""
}

func extractText(m map[string]any) string {
	if s := firstNonEmpty(m, "delta", "text", "result"); s != "" {
		return s
	}
	if msg, ok := m["message"].(map[string]any); ok {
		return firstNonEmpty(msg, "text", "content")
	}
	return ""
}
