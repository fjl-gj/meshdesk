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
	bin, ver := detectBinary("claude", "claude.cmd", "claude.exe")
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
	bin := resolveProviderExecBinary(p.ID(), info, req.OriginForm)
	if bin == "" {
		return TurnResult{}, fmt.Errorf("未检测到 claude CLI，请在电脑端安装 Claude Code 后重试")
	}

	args := []string{
		"-p", req.Prompt,
		"--output-format", "stream-json",
		"--verbose",
		"--include-partial-messages",
	}
	if strings.EqualFold(strings.TrimSpace(req.PermissionMode), "readonly") {
		args = append(args, "--permission-mode", "plan")
	} else {
		args = append(args, "--dangerously-skip-permissions")
	}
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

	var (
		fullText      strings.Builder
		streamedDelta bool
		resultErr     string
	)
	remoteID := req.RemoteSessionID

	err := runStreamLines(ctx, bin, args, req.Workdir, func(line string) {
		var evt map[string]any
		if json.Unmarshal([]byte(line), &evt) != nil {
			return
		}
		if sid := firstNonEmpty(evt, "session_id"); sid != "" {
			remoteID = sid
			emit(StreamEvent{Type: "session", RemoteSessionID: sid})
		}
		typ, _ := evt["type"].(string)
		switch typ {
		case "stream_event":
			inner, _ := evt["event"].(map[string]any)
			if inner == nil {
				return
			}
			innerType, _ := inner["type"].(string)
			if innerType == "content_block_delta" {
				delta, _ := inner["delta"].(map[string]any)
				if delta != nil && delta["type"] == "text_delta" {
					if txt, _ := delta["text"].(string); txt != "" {
						streamedDelta = true
						fullText.WriteString(txt)
						emit(StreamEvent{Type: "delta", Text: txt})
					}
				} else if delta != nil && delta["type"] == "thinking_delta" {
					if think, _ := delta["thinking"].(string); think != "" {
						emit(StreamEvent{Type: "thought", Text: think})
					} else {
						emit(StreamEvent{Type: "status", Text: "Claude 正在深度推理..."})
					}
				}
			}
		case "assistant":
			if msg, ok := evt["message"].(map[string]any); ok {
				if arr, ok := msg["content"].([]any); ok {
					for _, raw := range arr {
						block, _ := raw.(map[string]any)
						bType, _ := block["type"].(string)
						if bType == "text" && !streamedDelta {
							if txt, _ := block["text"].(string); txt != "" {
								if fullText.Len() > 0 && !strings.HasSuffix(fullText.String(), "\n") {
									fullText.WriteString("\n\n")
									emit(StreamEvent{Type: "delta", Text: "\n\n"})
								}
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
			streamedDelta = false
		case "result":
			if isErr, _ := evt["is_error"].(bool); isErr {
				if msg := firstNonEmpty(evt, "result", "error"); msg != "" {
					resultErr = msg
				}
			} else if fullText.Len() == 0 {
				if txt := firstNonEmpty(evt, "result"); txt != "" {
					fullText.WriteString(txt)
					emit(StreamEvent{Type: "delta", Text: txt})
				}
			}
		}
	})

	if err != nil {
		return TurnResult{AssistantText: strings.TrimSpace(fullText.String()), RemoteSessionID: remoteID}, err
	}
	if resultErr != "" {
		return TurnResult{AssistantText: strings.TrimSpace(fullText.String()), RemoteSessionID: remoteID}, fmt.Errorf("%s", resultErr)
	}
	return TurnResult{AssistantText: strings.TrimSpace(fullText.String()), RemoteSessionID: remoteID}, nil
}
