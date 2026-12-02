package provider

import (
	"context"
	"encoding/json"
	"fmt"
	"strings"
)

type CodexProvider struct{}

func NewCodexProvider() *CodexProvider { return &CodexProvider{} }

func (p *CodexProvider) ID() string { return "codex" }

func (p *CodexProvider) Info() ProviderInfo {
	bin, ver := detectBinary("codex", "codex.exe")
	return ProviderInfo{
		ID:          p.ID(),
		Name:        "ChatGPT / Codex",
		Available:   bin != "",
		BinaryPath:  bin,
		Version:     ver,
		Description: "OpenAI Codex CLI（流式 JSONL + 原生多轮续聊）",
		Models:      fetchCodexModels(),
	}
}

func (p *CodexProvider) RunTurn(
	ctx context.Context,
	req TurnRequest,
	emit func(StreamEvent),
) (TurnResult, error) {
	info := p.Info()
	if !info.Available {
		return TurnResult{}, fmt.Errorf("未检测到 codex CLI，请先安装并登录 Codex")
	}

	var args []string
	if req.RemoteSessionID != "" {
		// codex exec resume [OPTIONS] [SESSION_ID] [PROMPT] (note: resume does NOT accept --sandbox)
		args = []string{"exec", "resume", "--json", "--skip-git-repo-check"}
		if req.Model != "" && !strings.HasPrefix(req.Model, "MODEL_") {
			args = append(args, "-m", req.Model)
		}
		if eff := normalizeEffort(req.ReasoningEffort); eff != "" {
			args = append(args, "-c", fmt.Sprintf(`model_reasoning_effort="%s"`, eff))
		}
		args = append(args, req.RemoteSessionID, req.Prompt)
	} else {
		args = []string{"exec", "--json", "--skip-git-repo-check", "--sandbox", "workspace-write"}
		if req.Model != "" && !strings.HasPrefix(req.Model, "MODEL_") {
			args = append(args, "-m", req.Model)
		}
		if eff := normalizeEffort(req.ReasoningEffort); eff != "" {
			args = append(args, "-c", fmt.Sprintf(`model_reasoning_effort="%s"`, eff))
		}
		if req.Workdir != "" {
			args = append(args, "-C", req.Workdir)
		}
		args = append(args, req.Prompt)
	}

	emit(StreamEvent{Type: "status", Text: "正在启动 Codex..."})

	var fullText strings.Builder
	remoteID := req.RemoteSessionID

	err := runStreamLines(ctx, info.BinaryPath, args, req.Workdir, func(line string) {
		var evt map[string]any
		if json.Unmarshal([]byte(line), &evt) != nil {
			fullText.WriteString(line + "\n")
			emit(StreamEvent{Type: "delta", Text: line + "\n"})
			return
		}
		typ, _ := evt["type"].(string)
		if tid, ok := evt["thread_id"].(string); ok && tid != "" {
			remoteID = tid
			emit(StreamEvent{Type: "session", RemoteSessionID: tid})
		}
		item, _ := evt["item"].(map[string]any)
		if item == nil {
			return
		}
		itemType, _ := item["type"].(string)
		switch itemType {
		case "agent_message":
			if txt, ok := item["text"].(string); ok && txt != "" && typ == "item.completed" {
				fullText.WriteString(txt)
				emit(StreamEvent{Type: "delta", Text: txt})
			}
		case "command_execution":
			cmd, _ := item["command"].(string)
			emit(StreamEvent{Type: "tool", ToolName: "shell", Text: cmd})
		case "file_change":
			emit(StreamEvent{Type: "tool", ToolName: "file_edit", Text: "正在修改工作区文件"})
		}
	})

	if err != nil {
		return TurnResult{AssistantText: fullText.String(), RemoteSessionID: remoteID}, err
	}
	return TurnResult{AssistantText: strings.TrimSpace(fullText.String()), RemoteSessionID: remoteID}, nil
}
