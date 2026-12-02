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

	// Primary path: persistent `codex app-server` JSON-RPC (T3 Code architecture)
	// Supports native thread/resume, real-time token streaming, effort control, and graceful turn/interrupt.
	res, err := getCodexAppServerClient(info.BinaryPath).runTurn(ctx, req, emit)
	if err == nil {
		return res, nil
	}
	if ctx.Err() != nil {
		return res, err
	}
	// Only fall back to one-shot `codex exec` if an older Codex CLI lacks `app-server` support.
	lowerErr := strings.ToLower(err.Error())
	if !strings.Contains(lowerErr, "initialize failed") && !strings.Contains(lowerErr, "unrecognized subcommand") {
		return res, err
	}

	return p.runExecFallback(ctx, info.BinaryPath, req, emit)
}

func (p *CodexProvider) runExecFallback(
	ctx context.Context,
	bin string,
	req TurnRequest,
	emit func(StreamEvent),
) (TurnResult, error) {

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

	err := runStreamLines(ctx, bin, args, req.Workdir, func(line string) {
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
