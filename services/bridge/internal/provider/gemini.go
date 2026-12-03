package provider

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strings"
)

// GeminiProvider integrates Google Gemini CLI (@google/gemini-cli) via headless stream-json + --resume.
type GeminiProvider struct{}

func NewGeminiProvider() *GeminiProvider { return &GeminiProvider{} }

func (g *GeminiProvider) ID() string { return "gemini" }

func (g *GeminiProvider) detect() (string, string) {
	if p, v := detectBinary("gemini", "gemini.cmd", "gemini.exe"); p != "" {
		return p, v
	}
	var cands []string
	if runtime.GOOS == "windows" {
		appData := os.Getenv("APPDATA")
		cands = append(cands,
			filepath.Join(appData, "npm", "gemini.cmd"),
			filepath.Join(appData, "npm", "gemini.exe"),
			`D:\sys_install\gemini\gemini.cmd`,
		)
	} else {
		home, _ := os.UserHomeDir()
		cands = append(cands,
			filepath.Join(home, ".npm-global", "bin", "gemini"),
			filepath.Join(home, ".local", "bin", "gemini"),
			"/opt/homebrew/bin/gemini",
			"/usr/local/bin/gemini",
		)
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

func (g *GeminiProvider) Info() ProviderInfo {
	bin, ver := g.detect()
	return ProviderInfo{
		ID:          g.ID(),
		Name:        "Gemini CLI",
		Available:   bin != "",
		BinaryPath:  bin,
		Version:     ver,
		Description: "Google Gemini CLI（--output-format stream-json + --resume 续聊）",
		Models: []ModelOption{
			{ID: "gemini-2.5-pro", Name: "Gemini 2.5 Pro"},
			{ID: "gemini-2.5-flash", Name: "Gemini 2.5 Flash"},
			{ID: "gemini-3-pro-preview", Name: "Gemini 3 Pro Preview"},
		},
	}
}

func (g *GeminiProvider) RunTurn(
	ctx context.Context,
	req TurnRequest,
	emit func(StreamEvent),
) (TurnResult, error) {
	bin, _ := g.detect()
	if bin == "" {
		return TurnResult{}, fmt.Errorf("未检测到 gemini CLI，请先安装: npm i -g @google/gemini-cli")
	}
	args := []string{
		"--output-format", "stream-json",
		"--yolo",
	}
	if sid := strings.TrimSpace(req.RemoteSessionID); sid != "" {
		args = append(args, "--resume", sid)
	}
	if m := strings.TrimSpace(req.Model); m != "" && !strings.HasPrefix(m, "MODEL_") {
		args = append(args, "--model", m)
	}
	args = append(args, "--prompt", req.Prompt)

	emit(StreamEvent{Type: "status", Text: "正在启动 Gemini CLI..."})

	var (
		fullText  strings.Builder
		resultErr string
	)
	remoteID := strings.TrimSpace(req.RemoteSessionID)

	err := runStreamLines(ctx, bin, args, req.Workdir, func(line string) {
		parseGeminiStreamLine(line, &remoteID, &fullText, &resultErr, emit)
	})
	if err == nil && resultErr != "" {
		err = fmt.Errorf("%s", resultErr)
	}
	return TurnResult{
		AssistantText:   strings.TrimSpace(fullText.String()),
		RemoteSessionID: remoteID,
	}, err
}

func parseGeminiStreamLine(
	line string,
	remoteID *string,
	fullText *strings.Builder,
	resultErr *string,
	emit func(StreamEvent),
) {
	var evt map[string]any
	if json.Unmarshal([]byte(line), &evt) != nil {
		return
	}
	if sid := firstNonEmpty(evt, "session_id", "sessionId"); sid != "" && sid != *remoteID {
		*remoteID = sid
		emit(StreamEvent{Type: "session", RemoteSessionID: sid})
	}
	typ := strings.ToLower(firstNonEmpty(evt, "type"))
	switch typ {
	case "init":
		emit(StreamEvent{Type: "status", Text: "Gemini CLI 会话已就绪"})
	case "message":
		role := strings.ToLower(firstNonEmpty(evt, "role"))
		if role != "assistant" && role != "model" {
			return
		}
		if txt := firstNonEmpty(evt, "content", "text", "delta"); txt != "" {
			fullText.WriteString(txt)
			emit(StreamEvent{Type: "delta", Text: txt})
		}
	case "tool_use":
		name := firstNonEmpty(evt, "tool_name", "name")
		if name == "" {
			name = "tool"
		}
		emit(StreamEvent{Type: "tool", ToolName: name, Text: "调用工具 " + name})
	case "tool_result":
		status := strings.ToLower(firstNonEmpty(evt, "status"))
		if status == "error" {
			if msg := firstNonEmpty(evt, "output", "error"); msg != "" {
				emit(StreamEvent{Type: "status", Text: "工具执行异常: " + msg})
			}
		}
	case "error":
		if msg := firstNonEmpty(evt, "message", "error"); msg != "" {
			*resultErr = msg
		}
	case "result":
		status := strings.ToLower(firstNonEmpty(evt, "status"))
		if status == "error" {
			if msg := firstNonEmpty(evt, "error", "message"); msg != "" {
				*resultErr = msg
			}
		} else if fullText.Len() == 0 {
			if txt := firstNonEmpty(evt, "response", "result", "content"); txt != "" {
				fullText.WriteString(txt)
				emit(StreamEvent{Type: "delta", Text: txt})
			}
		}
	}
}
