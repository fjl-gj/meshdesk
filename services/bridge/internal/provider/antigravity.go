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
	if !info.Available {
		return TurnResult{}, fmt.Errorf("未检测到 agy CLI，请在电脑端安装 Antigravity CLI 后重试")
	}

	if strings.EqualFold(strings.TrimSpace(req.PermissionMode), "readonly") {
		roClient := getAgyReadonlyACPClient(info.BinaryPath, "antigravity")
		return roClient.runTurn(ctx, req, emit)
	}

	// Primary path: native ACP connected directly to Antigravity IDE's app-data-dir (~/.gemini/antigravity).
	// This natively resumes desktop IDE conversations and syncs new sessions back to the desktop IDE.
	ideClient := getAgyACPClient(info.BinaryPath, "antigravity")
	res, err := ideClient.runTurn(ctx, req, emit)
	if err != nil && strings.TrimSpace(req.RemoteSessionID) != "" && isTrajectoryNotFound(err) {
		// Fallback only if the conversation was originally created in ~/.gemini/antigravity-cli
		cliClient := getAgyACPClient(info.BinaryPath, "antigravity-cli")
		return cliClient.runTurn(ctx, req, emit)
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
