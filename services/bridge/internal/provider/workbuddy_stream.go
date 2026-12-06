package provider

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

type wbStreamState struct {
	remoteID      string
	fullText      strings.Builder
	streamedDelta bool
	resultErr     string
}

func workbuddyExtraEnv() []string {
	home, err := os.UserHomeDir()
	if err != nil || home == "" {
		return nil
	}
	wbDir := filepath.Join(home, ".workbuddy")
	if info, err := os.Stat(wbDir); err != nil || !info.IsDir() {
		return nil
	}
	var env []string
	if strings.TrimSpace(os.Getenv("CODEBUDDY_CONFIG_DIR")) == "" {
		env = append(env, "CODEBUDDY_CONFIG_DIR="+wbDir)
	}
	if strings.TrimSpace(os.Getenv("WORKBUDDY_CONFIG_DIR")) == "" {
		env = append(env, "WORKBUDDY_CONFIG_DIR="+wbDir)
	}
	return env
}

func buildWorkBuddyStreamArgs(extra []string, req TurnRequest) []string {
	args := append(append([]string(nil), extra...),
		"-p", req.Prompt,
		"--output-format", "stream-json",
		"--verbose",
		"--include-partial-messages",
	)
	if strings.EqualFold(strings.TrimSpace(req.PermissionMode), "readonly") {
		args = append(args, "--permission-mode", "plan")
	} else {
		args = append(args, "--dangerously-skip-permissions")
	}
	if req.RemoteSessionID != "" {
		args = append(args, "--resume", req.RemoteSessionID)
	}
	model := strings.TrimSpace(req.Model)
	if model != "" && model != "default" && model != "default-model" && !strings.HasPrefix(model, "MODEL_") {
		args = append(args, "--model", model)
	}
	return args
}

func runWorkBuddyStreamTurn(
	ctx context.Context,
	bin string,
	extra []string,
	req TurnRequest,
	emit func(StreamEvent),
) (TurnResult, error) {
	args := buildWorkBuddyStreamArgs(extra, req)
	if emit != nil {
		emit(StreamEvent{Type: "status", Text: "正在启动 WorkBuddy..."})
	}
	st := &wbStreamState{remoteID: req.RemoteSessionID}
	err := runStreamLinesWithEnv(ctx, bin, args, req.Workdir, workbuddyExtraEnv(), func(line string) {
		parseWorkBuddyStreamLine(line, st, emit)
	})
	text := strings.TrimSpace(st.fullText.String())
	if err != nil {
		return TurnResult{AssistantText: text, RemoteSessionID: st.remoteID}, err
	}
	if st.resultErr != "" {
		return TurnResult{AssistantText: text, RemoteSessionID: st.remoteID}, fmt.Errorf("%s", formatWorkBuddyError(st.resultErr))
	}
	return TurnResult{AssistantText: text, RemoteSessionID: st.remoteID}, nil
}

func formatWorkBuddyError(raw string) string {
	low := strings.ToLower(raw)
	if strings.Contains(low, "authentication required") || strings.Contains(low, "/login") {
		return "WorkBuddy CLI 尚未授权登录（桌面客户端凭证与命令行隔离）。请在本机终端运行 codebuddy 完成 /login 登录，或配置 CODEBUDDY_API_KEY 环境变量后重试。"
	}
	return raw
}

func parseWorkBuddyStreamLine(line string, st *wbStreamState, emit func(StreamEvent)) {
	var evt map[string]any
	if json.Unmarshal([]byte(line), &evt) != nil {
		return
	}
	send := func(ev StreamEvent) {
		if emit != nil {
			emit(ev)
		}
	}
	if sid := firstNonEmpty(evt, "session_id"); sid != "" && sid != st.remoteID {
		st.remoteID = sid
		send(StreamEvent{Type: "session", RemoteSessionID: sid})
	}
	typ, _ := evt["type"].(string)
	switch typ {
	case "stream_event":
		inner, _ := evt["event"].(map[string]any)
		if inner == nil {
			return
		}
		if innerType, _ := inner["type"].(string); innerType == "content_block_delta" {
			delta, _ := inner["delta"].(map[string]any)
			if delta == nil {
				return
			}
			switch delta["type"] {
			case "text_delta":
				if txt, _ := delta["text"].(string); txt != "" {
					st.streamedDelta = true
					st.fullText.WriteString(txt)
					send(StreamEvent{Type: "delta", Text: txt})
				}
			case "thinking_delta":
				if think, _ := delta["thinking"].(string); think != "" {
					send(StreamEvent{Type: "thought", Text: think})
				}
			}
		}
	case "assistant":
		msg, _ := evt["message"].(map[string]any)
		arr, _ := msg["content"].([]any)
		for _, raw := range arr {
			block, _ := raw.(map[string]any)
			switch bType, _ := block["type"].(string); bType {
			case "text":
				if txt, _ := block["text"].(string); txt != "" && !st.streamedDelta {
					if strings.Contains(strings.ToLower(txt), "authentication required") {
						st.resultErr = txt
						continue
					}
					if st.fullText.Len() > 0 && !strings.HasSuffix(st.fullText.String(), "\n") {
						st.fullText.WriteString("\n\n")
						send(StreamEvent{Type: "delta", Text: "\n\n"})
					}
					st.fullText.WriteString(txt)
					send(StreamEvent{Type: "delta", Text: txt})
				}
			case "thinking":
				if think, _ := block["thinking"].(string); think != "" {
					send(StreamEvent{Type: "thought", Text: think})
				}
			case "tool_use":
				name, _ := block["name"].(string)
				send(StreamEvent{Type: "tool", ToolName: name, Text: "调用工具 " + name})
			}
		}
		st.streamedDelta = false
	case "result":
		if isErr, _ := evt["is_error"].(bool); isErr {
			if msg := firstNonEmpty(evt, "result", "error"); msg != "" {
				st.resultErr = msg
			} else if arr, ok := evt["errors"].([]any); ok {
				for _, item := range arr {
					if s, _ := item.(string); strings.TrimSpace(s) != "" {
						st.resultErr = strings.TrimSpace(s)
						break
					}
				}
			}
		} else if st.fullText.Len() == 0 {
			if txt := firstNonEmpty(evt, "result"); txt != "" {
				st.fullText.WriteString(txt)
				send(StreamEvent{Type: "delta", Text: txt})
			}
		}
	}
}
