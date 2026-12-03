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

// DshProvider integrates DeepSeek Harness (dsh / @deepseek-ai/dsh) via headless --json mode.
type DshProvider struct{}

func NewDshProvider() *DshProvider { return &DshProvider{} }

func (d *DshProvider) ID() string { return "dsh" }

func (d *DshProvider) detect() (string, string) {
	if p, v := detectBinary("dsh", "dsh.cmd", "dsh.exe"); p != "" {
		return p, v
	}
	var cands []string
	if runtime.GOOS == "windows" {
		appData := os.Getenv("APPDATA")
		cands = append(cands,
			filepath.Join(appData, "npm", "dsh.cmd"),
			filepath.Join(appData, "npm", "dsh.exe"),
			`D:\sys_install\dsh\dsh.exe`,
		)
	} else {
		home, _ := os.UserHomeDir()
		cands = append(cands,
			filepath.Join(home, ".npm-global", "bin", "dsh"),
			filepath.Join(home, ".local", "bin", "dsh"),
			"/opt/homebrew/bin/dsh",
			"/usr/local/bin/dsh",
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

func (d *DshProvider) Info() ProviderInfo {
	bin, ver := d.detect()
	return ProviderInfo{
		ID:          "dsh",
		Name:        "DeepSeek (dsh)",
		Available:   bin != "",
		BinaryPath:  bin,
		Version:     ver,
		Description: "DeepSeek Harness CLI（--profile headless --json + --session-id 续聊）",
		Models: []ModelOption{
			{ID: "deepseek-chat", Name: "DeepSeek Chat"},
			{ID: "deepseek-reasoner", Name: "DeepSeek Reasoner"},
		},
	}
}

func (d *DshProvider) RunTurn(
	ctx context.Context,
	req TurnRequest,
	emit func(StreamEvent),
) (TurnResult, error) {
	bin, _ := d.detect()
	if bin == "" {
		return TurnResult{}, fmt.Errorf("未检测到 dsh CLI，请先安装: npm i -g @deepseek-ai/dsh")
	}
	args := []string{"--profile", "headless", "--json", "--approval-policy", "never"}
	if sid := strings.TrimSpace(req.RemoteSessionID); sid != "" {
		args = append(args, "--session-id", sid)
	}
	if m := strings.TrimSpace(req.Model); m != "" && !strings.HasPrefix(m, "MODEL_") {
		args = append(args, "--model", m)
	}
	args = append(args, req.Prompt)

	emit(StreamEvent{Type: "status", Text: "正在运行 DeepSeek Harness (dsh)..."})

	var (
		fullText      strings.Builder
		streamedDelta bool
		resultErr     string
	)
	remoteID := strings.TrimSpace(req.RemoteSessionID)

	err := runStreamLines(ctx, bin, args, req.Workdir, func(line string) {
		parseDshStreamLine(line, &remoteID, &fullText, &streamedDelta, &resultErr, emit)
	})
	if err == nil && resultErr != "" {
		err = fmt.Errorf("%s", resultErr)
	}
	return TurnResult{
		AssistantText:   strings.TrimSpace(fullText.String()),
		RemoteSessionID: remoteID,
	}, err
}

func parseDshStreamLine(
	line string,
	remoteID *string,
	fullText *strings.Builder,
	streamedDelta *bool,
	resultErr *string,
	emit func(StreamEvent),
) {
	var evt map[string]any
	if json.Unmarshal([]byte(line), &evt) != nil {
		// Fallback for plain text output if dsh prints non-JSON lines.
		*streamedDelta = true
		fullText.WriteString(line)
		fullText.WriteByte('\n')
		emit(StreamEvent{Type: "delta", Text: line + "\n"})
		return
	}
	if sid := firstNonEmpty(evt, "session_id", "sessionId"); sid != "" && sid != *remoteID {
		*remoteID = sid
		emit(StreamEvent{Type: "session", RemoteSessionID: sid})
	}
	typ := strings.ToLower(firstNonEmpty(evt, "type", "event"))
	switch {
	case strings.Contains(typ, "reason") || strings.Contains(typ, "think"):
		emit(StreamEvent{Type: "status", Text: "DeepSeek 正在深度推理..."})
	case strings.Contains(typ, "tool"):
		name := firstNonEmpty(evt, "tool_name", "toolName", "name")
		if name == "" {
			name = "tool"
		}
		detail := firstNonEmpty(evt, "detail", "summary", "command", "path")
		emit(StreamEvent{Type: "tool", ToolName: name, Text: detail})
	case strings.Contains(typ, "error") || strings.Contains(typ, "fail"):
		if msg := firstNonEmpty(evt, "error", "message", "detail"); msg != "" {
			*resultErr = msg
		}
	case strings.Contains(typ, "delta") || strings.Contains(typ, "chunk"):
		if txt := firstNonEmpty(evt, "delta", "text", "content"); txt != "" {
			*streamedDelta = true
			fullText.WriteString(txt)
			emit(StreamEvent{Type: "delta", Text: txt})
		}
	case typ == "assistant" || typ == "message" || typ == "final" || typ == "result" || typ == "completed":
		role := strings.ToLower(firstNonEmpty(evt, "role"))
		if role != "" && role != "assistant" && role != "model" {
			return
		}
		if txt := firstNonEmpty(evt, "content", "text", "result", "output", "message"); txt != "" && !*streamedDelta {
			fullText.WriteString(txt)
			emit(StreamEvent{Type: "delta", Text: txt})
		}
	}
}
