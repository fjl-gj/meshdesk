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

type acpRPCMsg struct {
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

type agyACPClient struct {
	bin        string
	appDataDir string

	mu      sync.Mutex
	cmd     *exec.Cmd
	stdin   io.WriteCloser
	writeMu sync.Mutex
	nextID  atomic.Int64

	pendingMu sync.Mutex
	pending   map[int64]chan acpRPCMsg

	subMu sync.RWMutex
	subs  map[string]func(acpRPCMsg)
}

var (
	acpPoolMu sync.Mutex
	acpPool   = make(map[string]*agyACPClient)
)

func getAgyACPClient(bin, appDataDir string) *agyACPClient {
	key := bin + "|" + appDataDir
	acpPoolMu.Lock()
	defer acpPoolMu.Unlock()
	if c, ok := acpPool[key]; ok {
		return c
	}
	c := &agyACPClient{
		bin:        bin,
		appDataDir: appDataDir,
		pending:    make(map[int64]chan acpRPCMsg),
		subs:       make(map[string]func(acpRPCMsg)),
	}
	acpPool[key] = c
	return c
}

func (c *agyACPClient) ensureStarted(ctx context.Context) error {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.cmd != nil && c.cmd.Process != nil && c.stdin != nil {
		return nil
	}
	args := []string{
		"acp",
		"--app-data-dir", c.appDataDir,
		"--dangerously-skip-permissions",
		"--stdio",
	}
	cmd := procutil.HideWindow(exec.Command(c.bin, args...))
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
		"protocolVersion":    1,
		"clientCapabilities": map[string]any{},
		"clientInfo":         map[string]any{"name": "meshdesk", "version": "0.10.7"},
	})
	if err != nil {
		c.resetLocked()
		return fmt.Errorf("agy acp initialize failed: %w", err)
	}
	return nil
}

func (c *agyACPClient) resetLocked() {
	c.writeMu.Lock()
	if c.stdin != nil {
		_ = c.stdin.Close()
		c.stdin = nil
	}
	c.writeMu.Unlock()
	if c.cmd != nil && c.cmd.Process != nil {
		_ = c.cmd.Process.Kill()
	}
	c.cmd = nil
}

func (c *agyACPClient) shutdown() {
	c.mu.Lock()
	c.resetLocked()
	c.mu.Unlock()
}

// ShutdownAll terminates all persistent ACP and Codex app-server subprocesses.
func ShutdownAll() {
	acpPoolMu.Lock()
	clients := make([]*agyACPClient, 0, len(acpPool))
	for _, c := range acpPool {
		clients = append(clients, c)
	}
	acpPoolMu.Unlock()
	for _, c := range clients {
		c.shutdown()
	}
	shutdownCodexAppServer()
}

func (c *agyACPClient) sendJSON(v any) error {
	raw, err := json.Marshal(v)
	if err != nil {
		return err
	}
	raw = append(raw, '\n')
	c.writeMu.Lock()
	defer c.writeMu.Unlock()
	if c.stdin == nil {
		return fmt.Errorf("acp stdin closed")
	}
	_, err = c.stdin.Write(raw)
	return err
}

func (c *agyACPClient) callLocked(ctx context.Context, method string, params any) (json.RawMessage, error) {
	id := c.nextID.Add(1)
	ch := make(chan acpRPCMsg, 1)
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
			return nil, fmt.Errorf("acp connection closed")
		}
		if resp.Error != nil {
			return nil, fmt.Errorf("acp error (%d): %s", resp.Error.Code, resp.Error.Message)
		}
		return resp.Result, nil
	}
}

func (c *agyACPClient) call(ctx context.Context, method string, params any) (json.RawMessage, error) {
	if err := c.ensureStarted(ctx); err != nil {
		return nil, err
	}
	return c.callLocked(ctx, method, params)
}

func (c *agyACPClient) readLoop(cmd *exec.Cmd, r io.Reader) {
	sc := bufio.NewScanner(r)
	sc.Buffer(make([]byte, 0, 64*1024), 8*1024*1024)
	for sc.Scan() {
		line := strings.TrimSpace(sc.Text())
		if line == "" {
			continue
		}
		var msg acpRPCMsg
		if json.Unmarshal([]byte(line), &msg) != nil {
			continue
		}
		// Server-initiated request (has both id and method), e.g. session/request_permission
		if len(msg.ID) > 0 && msg.Method != "" {
			go c.handleServerRequest(msg)
			continue
		}
		// Response to our client request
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
		// Notification (e.g. session/update)
		if msg.Method == "session/update" {
			var p struct {
				SessionID string `json:"sessionId"`
			}
			if json.Unmarshal(msg.Params, &p) == nil && p.SessionID != "" {
				c.subMu.RLock()
				cb := c.subs[p.SessionID]
				c.subMu.RUnlock()
				if cb != nil {
					cb(msg)
				}
			}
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

func (c *agyACPClient) handleServerRequest(msg acpRPCMsg) {
	if msg.Method == "session/request_permission" {
		var p struct {
			Options []struct {
				OptionID string `json:"optionId"`
				Kind     string `json:"kind"`
			} `json:"options"`
		}
		_ = json.Unmarshal(msg.Params, &p)
		chosen := ""
		for _, opt := range p.Options {
			if strings.Contains(strings.ToLower(opt.Kind), "allow") {
				chosen = opt.OptionID
				break
			}
		}
		if chosen == "" && len(p.Options) > 0 {
			chosen = p.Options[0].OptionID
		}
		_ = c.sendJSON(map[string]any{
			"jsonrpc": "2.0",
			"id":      json.RawMessage(msg.ID),
			"result": map[string]any{
				"outcome": map[string]any{
					"outcome":  "selected",
					"optionId": chosen,
				},
			},
		})
		return
	}
	_ = c.sendJSON(map[string]any{
		"jsonrpc": "2.0",
		"id":      json.RawMessage(msg.ID),
		"error":   map[string]any{"code": -32601, "message": "method not supported"},
	})
}

func (c *agyACPClient) runTurn(
	ctx context.Context,
	req TurnRequest,
	emit func(StreamEvent),
) (TurnResult, error) {
	cwd := strings.TrimSpace(req.Workdir)
	if cwd == "" {
		cwd, _ = os.Getwd()
	}

	sessionID := strings.TrimSpace(req.RemoteSessionID)
	if sessionID != "" {
		emit(StreamEvent{Type: "status", Text: "正在连接原 Antigravity 会话..."})
		_, err := c.call(ctx, "session/resume", map[string]any{
			"sessionId":  sessionID,
			"cwd":        cwd,
			"mcpServers": []any{},
		})
		if err != nil {
			return TurnResult{}, err
		}
	} else {
		emit(StreamEvent{Type: "status", Text: "正在创建 Antigravity 会话..."})
		res, err := c.call(ctx, "session/new", map[string]any{
			"cwd":        cwd,
			"mcpServers": []any{},
		})
		if err != nil {
			return TurnResult{}, err
		}
		var created struct {
			SessionID string `json:"sessionId"`
		}
		if json.Unmarshal(res, &created) != nil || created.SessionID == "" {
			return TurnResult{}, fmt.Errorf("acp session/new returned empty sessionId")
		}
		sessionID = created.SessionID
		emit(StreamEvent{Type: "session", RemoteSessionID: sessionID})
	}

	// Set base model and reasoning effort via native ACP configOptions
	baseModel := strings.TrimSpace(req.Model)
	if baseModel != "" && !strings.HasPrefix(baseModel, "MODEL_") {
		bID, _, sufEff := splitEffortSuffix(baseModel, "")
		_, _ = c.call(ctx, "session/set_config_option", map[string]any{
			"sessionId": sessionID,
			"configId":  "model",
			"value":     bID,
		})
		eff := normalizeEffort(req.ReasoningEffort)
		if eff == "" {
			eff = sufEff
		}
		if eff != "" {
			_, _ = c.call(ctx, "session/set_config_option", map[string]any{
				"sessionId": sessionID,
				"configId":  "thought_level",
				"value":     eff,
			})
		}
	} else if eff := normalizeEffort(req.ReasoningEffort); eff != "" {
		_, _ = c.call(ctx, "session/set_config_option", map[string]any{
			"sessionId": sessionID,
			"configId":  "thought_level",
			"value":     eff,
		})
	}

	var (
		textMu   sync.Mutex
		fullText strings.Builder
	)
	c.subMu.Lock()
	c.subs[sessionID] = func(msg acpRPCMsg) {
		handleACPUpdate(msg.Params, &textMu, &fullText, emit)
	}
	c.subMu.Unlock()
	defer func() {
		c.subMu.Lock()
		delete(c.subs, sessionID)
		c.subMu.Unlock()
	}()

	emit(StreamEvent{Type: "status", Text: "Antigravity 正在思考..."})
	turnDone := make(chan struct{})
	defer close(turnDone)
	go func() {
		select {
		case <-turnDone:
			return
		case <-ctx.Done():
			_ = c.sendJSON(map[string]any{
				"jsonrpc": "2.0",
				"method":  "session/cancel",
				"params":  map[string]any{"sessionId": sessionID},
			})
		}
	}()

	_, err := c.call(ctx, "session/prompt", map[string]any{
		"sessionId": sessionID,
		"prompt": []map[string]any{
			{"type": "text", "text": req.Prompt},
		},
	})
	textMu.Lock()
	out := strings.TrimSpace(fullText.String())
	textMu.Unlock()
	if err != nil {
		return TurnResult{AssistantText: out, RemoteSessionID: sessionID}, err
	}
	return TurnResult{AssistantText: out, RemoteSessionID: sessionID}, nil
}

func handleACPUpdate(raw json.RawMessage, textMu *sync.Mutex, fullText *strings.Builder, emit func(StreamEvent)) {
	var p struct {
		Update map[string]any `json:"update"`
	}
	if json.Unmarshal(raw, &p) != nil || p.Update == nil {
		return
	}
	kind, _ := p.Update["sessionUpdate"].(string)
	switch kind {
	case "agent_message_chunk":
		if content, ok := p.Update["content"].(map[string]any); ok {
			if txt, _ := content["text"].(string); txt != "" {
				textMu.Lock()
				fullText.WriteString(txt)
				textMu.Unlock()
				emit(StreamEvent{Type: "delta", Text: txt})
			}
		}
	case "agent_thought_chunk":
		emit(StreamEvent{Type: "status", Text: "正在深度推理..."})
	case "tool_call", "tool_call_update":
		title, _ := p.Update["title"].(string)
		name, _ := p.Update["kind"].(string)
		if name == "" {
			name = "tool"
		}
		if title != "" {
			emit(StreamEvent{Type: "tool", ToolName: name, Text: title})
		}
	}
}
