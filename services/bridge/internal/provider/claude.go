package provider

import (
	"context"
	"encoding/json"
	"fmt"
	"strings"
)

type ClaudeProvider struct{}

func NewClaudeProvider() *ClaudeProvider { return &ClaudeProvider{} }

func (p *ClaudeProvider) ID() string { return "claude" }

func (p *ClaudeProvider) Info() ProviderInfo {
	bin, ver := detectBinary("claude", "claude.exe")
	return ProviderInfo{
		ID:          p.ID(),
		Name:        "Claude Code",
		Available:   bin != "",
		BinaryPath:  bin,
		Version:     ver,
		Description: "Anthropic Claude Code CLI（stream-json + --resume 续聊）",
		Models: []ModelOption{
			{ID: "claude-sonnet-4-5", Name: "Claude Sonnet 4.5", ReasoningLevels: []string{"low", "medium", "high", "max"}, DefaultReasoning: "medium"},
			{ID: "claude-opus-4-1", Name: "Claude Opus 4.1", ReasoningLevels: []string{"low", "medium", "high", "max"}, DefaultReasoning: "high"},
		},
	}
}

func (p *ClaudeProvider) RunTurn(
	ctx context.Context,
	req TurnRequest,
	emit func(StreamEvent),
) (TurnResult, error) {
	info := p.Info()
	if !info.Available {
		return TurnResult{}, fmt.Errorf("未检测到 claude CLI，请在电脑端安装 Claude Code 后重试")
	}

	args := []string{"-p", req.Prompt, "--output-format", "stream-json", "--verbose"}
	if req.RemoteSessionID != "" {
		args = append(args, "--resume", req.RemoteSessionID)
	}
	if req.Model != "" && !strings.HasPrefix(req.Model, "MODEL_") {
		args = append(args, "--model", req.Model)
	}
	if eff := normalizeEffort(req.ReasoningEffort); eff != "" {
		if eff == "xhigh" {
			eff = "max"
		}
		args = append(args, "--effort", eff)
	}

	emit(StreamEvent{Type: "status", Text: "正在启动 Claude Code..."})

	var fullText strings.Builder
	remoteID := req.RemoteSessionID

	err := runStreamLines(ctx, info.BinaryPath, args, req.Workdir, func(line string) {
		var evt map[string]any
		if json.Unmarshal([]byte(line), &evt) != nil {
			return
		}
		if sid := firstNonEmpty(evt, "session_id"); sid != "" {
			remoteID = sid
			emit(StreamEvent{Type: "session", RemoteSessionID: sid})
		}
		typ, _ := evt["type"].(string)
		if typ == "assistant" {
			if msg, ok := evt["message"].(map[string]any); ok {
				if arr, ok := msg["content"].([]any); ok {
					for _, raw := range arr {
						block, _ := raw.(map[string]any)
						bType, _ := block["type"].(string)
						if bType == "text" {
							if txt, _ := block["text"].(string); txt != "" {
								fullText.WriteString(txt)
								emit(StreamEvent{Type: "delta", Text: txt})
							}
						} else if bType == "tool_use" {
							name, _ := block["name"].(string)
							emit(StreamEvent{Type: "tool", ToolName: name, Text: "调用工具 " + name})
						}
					}
				}
			}
		}
	})

	if err != nil {
		return TurnResult{AssistantText: fullText.String(), RemoteSessionID: remoteID}, err
	}
	return TurnResult{AssistantText: strings.TrimSpace(fullText.String()), RemoteSessionID: remoteID}, nil
}
