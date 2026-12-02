package provider

import (
	"context"
	"encoding/json"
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

	args := []string{"-p", req.Prompt, "--output-format", "stream-json", "--sandbox"}
	if req.RemoteSessionID != "" {
		args = append(args, "--conversation", req.RemoteSessionID)
	}
	if req.Model != "" {
		args = append(args, "--model", req.Model)
	}

	emit(StreamEvent{Type: "status", Text: "正在启动 Antigravity Agent..."})

	var fullText strings.Builder
	remoteID := req.RemoteSessionID

	err := runStreamLines(ctx, info.BinaryPath, args, req.Workdir, func(line string) {
		var evt map[string]any
		if json.Unmarshal([]byte(line), &evt) != nil {
			fullText.WriteString(line + "\n")
			emit(StreamEvent{Type: "delta", Text: line + "\n"})
			return
		}
		if cid := firstNonEmpty(evt, "conversation_id", "conversationId", "session_id"); cid != "" {
			remoteID = cid
			emit(StreamEvent{Type: "session", RemoteSessionID: cid})
		}
		if toolName := firstNonEmpty(evt, "tool_name", "toolName"); toolName != "" {
			emit(StreamEvent{Type: "tool", ToolName: toolName, Text: firstNonEmpty(evt, "summary", "text")})
			return
		}
		if txt := extractText(evt); txt != "" {
			fullText.WriteString(txt)
			emit(StreamEvent{Type: "delta", Text: txt})
		}
	})

	if err != nil {
		return TurnResult{AssistantText: fullText.String(), RemoteSessionID: remoteID}, err
	}
	return TurnResult{AssistantText: strings.TrimSpace(fullText.String()), RemoteSessionID: remoteID}, nil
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
