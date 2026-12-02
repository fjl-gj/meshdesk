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

	args := []string{"-p", req.Prompt, "--output-format", "stream-json"}
	if req.RemoteSessionID != "" {
		args = append(args, "--conversation", req.RemoteSessionID)
	}
	modelID, effort := resolveAntigravityModelAndEffort(req.Model, req.ReasoningEffort)
	if modelID != "" {
		args = append(args, "--model", modelID)
	}
	if effort != "" {
		args = append(args, "--effort", effort)
	}

	emit(StreamEvent{Type: "status", Text: "正在启动 Antigravity Agent..."})

	var fullText strings.Builder
	remoteID := req.RemoteSessionID

	err := runStreamLines(ctx, info.BinaryPath, args, req.Workdir, func(line string) {
		var evt map[string]any
		if json.Unmarshal([]byte(line), &evt) != nil {
			if strings.HasPrefix(line, "warning:") {
				return
			}
			fullText.WriteString(line + "\n")
			emit(StreamEvent{Type: "delta", Text: line + "\n"})
			return
		}
		if cid := firstNonEmpty(evt, "conversation_id", "conversationId", "session_id"); cid != "" {
			remoteID = cid
			emit(StreamEvent{Type: "session", RemoteSessionID: cid})
		}

		// Handle modern agy CLI stream-json format: init / step_update / result
		if su, ok := evt["step_update"].(map[string]any); ok {
			if cid := firstNonEmpty(su, "conversation_id", "conversationId"); cid != "" && remoteID == "" {
				remoteID = cid
				emit(StreamEvent{Type: "session", RemoteSessionID: cid})
			}
			if td, _ := su["text_delta"].(string); td != "" {
				fullText.WriteString(td)
				emit(StreamEvent{Type: "delta", Text: td})
				return
			}
			stType := firstNonEmpty(su, "step_type", "stepType")
			if stType != "" && stType != "user_input" && stType != "agent_response" {
				summary := firstNonEmpty(su, "summary", "title", "tool_name")
				if summary == "" {
					summary = stType
				}
				emit(StreamEvent{Type: "tool", ToolName: stType, Text: summary})
			}
			return
		}
		if resObj, ok := evt["result"].(map[string]any); ok {
			if cid := firstNonEmpty(resObj, "conversation_id", "conversationId"); cid != "" {
				remoteID = cid
				emit(StreamEvent{Type: "session", RemoteSessionID: cid})
			}
			if status, _ := resObj["status"].(string); strings.EqualFold(status, "ERROR") || strings.EqualFold(status, "FAILED") {
				errMsg := firstNonEmpty(resObj, "error", "message", "response")
				if errMsg == "" {
					errMsg = "Antigravity 执行失败"
				}
				emit(StreamEvent{Type: "error", Text: errMsg})
				return
			}
			if fullText.Len() == 0 {
				if respTxt, _ := resObj["response"].(string); strings.TrimSpace(respTxt) != "" {
					fullText.WriteString(respTxt)
					emit(StreamEvent{Type: "delta", Text: respTxt})
				}
			}
			return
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
