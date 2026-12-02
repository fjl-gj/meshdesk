package provider

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"os/exec"
	"strings"
	"sync"
	"sync/atomic"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/procutil"
)

type codexRPCMsg struct {
	JSONRPC string          `json:"jsonrpc,omitempty"`
	ID      json.RawMessage `json:"id,omitempty"`
	Method  string          `json:"method,omitempty"`
	Params  json.RawMessage `json:"params,omitempty"`
	Result  json.RawMessage `json:"result,omitempty"`
	Error   *struct {
		Code    int    `json:"code"`
		Message string `json:"message"`
	} `json:"error,omitempty"`
}

type codexAppServerClient struct {
	bin string

	mu      sync.Mutex
	cmd     *exec.Cmd
	stdin   io.WriteCloser
	writeMu sync.Mutex
	nextID  atomic.Int64

	pendingMu sync.Mutex
	pending   map[int64]chan codexRPCMsg

	subMu sync.RWMutex
	subs  map[string]func(method string, params json.RawMessage)
}

var (
	codexServerMu     sync.Mutex
	codexServerClient *codexAppServerClient
)

func getCodexAppServerClient(bin string) *codexAppServerClient {
	codexServerMu.Lock()
	defer codexServerMu.Unlock()
	if codexServerClient != nil && codexServerClient.bin == bin {
		return codexServerClient
	}
	codexServerClient = &codexAppServerClient{
		bin:     bin,
		pending: make(map[int64]chan codexRPCMsg),
		subs:    make(map[string]func(string, json.RawMessage)),
	}
	return codexServerClient
}

func (c *codexAppServerClient) ensureStarted(ctx context.Context) error {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.cmd != nil && c.cmd.Process != nil && c.stdin != nil {
		return nil
	}
	cmd := procutil.HideWindow(exec.Command(c.bin, "app-server"))
	stdin, err := cmd.StdinPipe()
	if err != nil {
		return err
	}
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return err
	}
	cmd.Stderr = io.Discard
	if err := cmd.Start(); err != nil {
		return err
	}
	c.cmd = cmd
	c.stdin = stdin
	go c.readLoop(cmd, stdout)

	_, err = c.callLocked(ctx, "initialize", map[string]any{
		"clientInfo": map[string]any{
			"name":    "meshdesk",
			"version": "0.10.8",
		},
	})
	if err != nil {
		c.resetLocked()
		return fmt.Errorf("codex app-server initialize failed: %w", err)
	}
	_ = c.sendJSON(map[string]any{
		"jsonrpc": "2.0",
		"method":  "initialized",
		"params":  map[string]any{},
	})
	return nil
}

func (c *codexAppServerClient) resetLocked() {
	if c.stdin != nil {
		_ = c.stdin.Close()
		c.stdin = nil
	}
	if c.cmd != nil && c.cmd.Process != nil {
		_ = c.cmd.Process.Kill()
	}
	c.cmd = nil
}

func (c *codexAppServerClient) sendJSON(v any) error {
	raw, err := json.Marshal(v)
	if err != nil {
		return err
	}
	raw = append(raw, '\n')
	c.writeMu.Lock()
	defer c.writeMu.Unlock()
	if c.stdin == nil {
		return fmt.Errorf("codex app-server stdin closed")
	}
	_, err = c.stdin.Write(raw)
	return err
}

func (c *codexAppServerClient) callLocked(ctx context.Context, method string, params any) (json.RawMessage, error) {
	id := c.nextID.Add(1)
	ch := make(chan codexRPCMsg, 1)
	c.pendingMu.Lock()
	c.pending[id] = ch
	c.pendingMu.Unlock()

	defer func() {
		c.pendingMu.Lock()
		delete(c.pending, id)
		c.pendingMu.Unlock()
	}()

	req := map[string]any{
		"jsonrpc": "2.0",
		"id":      id,
		"method":  method,
		"params":  params,
	}
	if err := c.sendJSON(req); err != nil {
		return nil, err
	}
	select {
	case <-ctx.Done():
		return nil, ctx.Err()
	case resp, ok := <-ch:
		if !ok {
			return nil, fmt.Errorf("codex app-server connection closed")
		}
		if resp.Error != nil {
			return nil, fmt.Errorf("codex error (%d): %s", resp.Error.Code, resp.Error.Message)
		}
		return resp.Result, nil
	}
}

func (c *codexAppServerClient) call(ctx context.Context, method string, params any) (json.RawMessage, error) {
	if err := c.ensureStarted(ctx); err != nil {
		return nil, err
	}
	return c.callLocked(ctx, method, params)
}

func (c *codexAppServerClient) readLoop(cmd *exec.Cmd, r io.Reader) {
	sc := bufio.NewScanner(r)
	sc.Buffer(make([]byte, 0, 64*1024), 8*1024*1024)
	for sc.Scan() {
		line := strings.TrimSpace(sc.Text())
		if line == "" {
			continue
		}
		var msg codexRPCMsg
		if json.Unmarshal([]byte(line), &msg) != nil {
			continue
		}
		if len(msg.ID) > 0 && msg.Method != "" {
			go c.handleServerRequest(msg)
			continue
		}
		if len(msg.ID) > 0 && msg.Method == "" {
			var id int64
			if json.Unmarshal(msg.ID, &id) == nil {
				c.pendingMu.Lock()
				ch := c.pending[id]
				c.pendingMu.Unlock()
				if ch != nil {
					ch <- msg
				}
			}
			continue
		}
		if msg.Method != "" {
			var meta struct {
				ThreadID string `json:"threadId"`
			}
			_ = json.Unmarshal(msg.Params, &meta)
			c.subMu.RLock()
			if meta.ThreadID != "" {
				if cb := c.subs[meta.ThreadID]; cb != nil {
					cb(msg.Method, msg.Params)
				}
			} else {
				for _, cb := range c.subs {
					cb(msg.Method, msg.Params)
				}
			}
			c.subMu.RUnlock()
		}
	}
	_ = cmd.Wait()
	c.mu.Lock()
	if c.cmd == cmd {
		c.resetLocked()
	}
	c.mu.Unlock()
	c.pendingMu.Lock()
	for id, ch := range c.pending {
		close(ch)
		delete(c.pending, id)
	}
	c.pendingMu.Unlock()
}

func (c *codexAppServerClient) handleServerRequest(msg codexRPCMsg) {
	switch msg.Method {
	case "item/commandExecution/requestApproval", "item/fileChange/requestApproval":
		_ = c.sendJSON(map[string]any{
			"jsonrpc": "2.0",
			"id":      json.RawMessage(msg.ID),
			"result":  map[string]any{"decision": "accept"},
		})
	default:
		_ = c.sendJSON(map[string]any{
			"jsonrpc": "2.0",
			"id":      json.RawMessage(msg.ID),
			"error":   map[string]any{"code": -32601, "message": "unsupported server request"},
		})
	}
}

func extractThreadID(raw json.RawMessage) string {
	var resp struct {
		ThreadID string `json:"threadId"`
		Thread   struct {
			ID string `json:"id"`
		} `json:"thread"`
	}
	if json.Unmarshal(raw, &resp) != nil {
		return ""
	}
	if resp.Thread.ID != "" {
		return resp.Thread.ID
	}
	return resp.ThreadID
}

func (c *codexAppServerClient) runTurn(
	ctx context.Context,
	req TurnRequest,
	emit func(StreamEvent),
) (TurnResult, error) {
	cwd := strings.TrimSpace(req.Workdir)
	if cwd == "" {
		cwd, _ = os.Getwd()
	}
	model := strings.TrimSpace(req.Model)
	if strings.HasPrefix(model, "MODEL_") {
		model = ""
	}
	effort := normalizeEffort(req.ReasoningEffort)

	threadID := strings.TrimSpace(req.RemoteSessionID)
	if threadID != "" {
		emit(StreamEvent{Type: "status", Text: "正在连接原 Codex 会话..."})
		params := map[string]any{
			"threadId":       threadID,
			"cwd":            cwd,
			"approvalPolicy": "never",
			"sandbox":        "workspace-write",
		}
		if model != "" {
			params["model"] = model
		}
		res, err := c.call(ctx, "thread/resume", params)
		if err != nil {
			return TurnResult{}, err
		}
		if tid := extractThreadID(res); tid != "" {
			threadID = tid
		}
	} else {
		emit(StreamEvent{Type: "status", Text: "正在创建 Codex 会话..."})
		params := map[string]any{
			"cwd":            cwd,
			"approvalPolicy": "never",
			"sandbox":        "workspace-write",
		}
		if model != "" {
			params["model"] = model
		}
		res, err := c.call(ctx, "thread/start", params)
		if err != nil {
			return TurnResult{}, err
		}
		threadID = extractThreadID(res)
		if threadID == "" {
			return TurnResult{}, fmt.Errorf("codex thread/start returned empty threadId")
		}
		emit(StreamEvent{Type: "session", RemoteSessionID: threadID})
	}

	var (
		fullText strings.Builder
		gotDelta bool
		turnErr  string
		doneOnce sync.Once
	)
	doneCh := make(chan struct{})
	finish := func() { doneOnce.Do(func() { close(doneCh) }) }

	c.subMu.Lock()
	c.subs[threadID] = func(method string, params json.RawMessage) {
		switch method {
		case "item/agentMessage/delta":
			var d struct {
				Delta string `json:"delta"`
			}
			if json.Unmarshal(params, &d) == nil && d.Delta != "" {
				gotDelta = true
				fullText.WriteString(d.Delta)
				emit(StreamEvent{Type: "delta", Text: d.Delta})
			}
		case "item/reasoning/summaryTextDelta", "item/reasoning/textDelta":
			emit(StreamEvent{Type: "status", Text: "Codex 正在深度推理..."})
		case "item/started":
			var it struct {
				Item map[string]any `json:"item"`
			}
			if json.Unmarshal(params, &it) == nil && it.Item != nil {
				typ, _ := it.Item["type"].(string)
				switch typ {
				case "commandExecution":
					cmd, _ := it.Item["command"].(string)
					emit(StreamEvent{Type: "tool", ToolName: "shell", Text: cmd})
				case "fileChange":
					emit(StreamEvent{Type: "tool", ToolName: "file_edit", Text: "正在修改工作区文件"})
				case "mcpToolCall":
					tool, _ := it.Item["tool"].(string)
					emit(StreamEvent{Type: "tool", ToolName: tool, Text: "调用工具 " + tool})
				}
			}
		case "item/completed":
			if !gotDelta {
				var it struct {
					Item map[string]any `json:"item"`
				}
				if json.Unmarshal(params, &it) == nil && it.Item != nil {
					typ, _ := it.Item["type"].(string)
					if typ == "agentMessage" {
						if txt, _ := it.Item["text"].(string); txt != "" {
							fullText.WriteString(txt)
							emit(StreamEvent{Type: "delta", Text: txt})
						}
					}
				}
			}
		case "turn/completed":
			var tc struct {
				Turn struct {
					Status string `json:"status"`
					Error  *struct {
						Message string `json:"message"`
					} `json:"error"`
				} `json:"turn"`
			}
			if json.Unmarshal(params, &tc) == nil {
				if tc.Turn.Error != nil && tc.Turn.Error.Message != "" {
					turnErr = tc.Turn.Error.Message
				} else if tc.Turn.Status == "failed" {
					turnErr = "Codex 回合执行失败"
				}
			}
			finish()
		case "error":
			var er struct {
				Message string `json:"message"`
			}
			if json.Unmarshal(params, &er) == nil && er.Message != "" {
				turnErr = er.Message
			}
		}
	}
	c.subMu.Unlock()
	defer func() {
		c.subMu.Lock()
		delete(c.subs, threadID)
		c.subMu.Unlock()
	}()

	turnParams := map[string]any{
		"threadId": threadID,
		"input": []map[string]any{
			{"type": "text", "text": req.Prompt},
		},
	}
	if model != "" {
		turnParams["model"] = model
	}
	if effort != "" {
		turnParams["effort"] = effort
	}

	emit(StreamEvent{Type: "status", Text: "Codex 正在思考..."})
	turnRes, err := c.call(ctx, "turn/start", turnParams)
	if err != nil {
		return TurnResult{RemoteSessionID: threadID}, err
	}
	var started struct {
		TurnID string `json:"turnId"`
		Turn   struct {
			ID string `json:"id"`
		} `json:"turn"`
	}
	_ = json.Unmarshal(turnRes, &started)
	turnID := started.Turn.ID
	if turnID == "" {
		turnID = started.TurnID
	}

	select {
	case <-doneCh:
	case <-ctx.Done():
		if turnID != "" {
			_ = c.sendJSON(map[string]any{
				"jsonrpc": "2.0",
				"id":      c.nextID.Add(1),
				"method":  "turn/interrupt",
				"params":  map[string]any{"threadId": threadID, "turnId": turnID},
			})
		}
		return TurnResult{AssistantText: strings.TrimSpace(fullText.String()), RemoteSessionID: threadID}, ctx.Err()
	}

	if turnErr != "" {
		return TurnResult{AssistantText: strings.TrimSpace(fullText.String()), RemoteSessionID: threadID}, fmt.Errorf("%s", turnErr)
	}
	return TurnResult{AssistantText: strings.TrimSpace(fullText.String()), RemoteSessionID: threadID}, nil
}
