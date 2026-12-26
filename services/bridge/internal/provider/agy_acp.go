package provider

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"time"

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

type agyLoadedSession struct {
	cwd           string
	model         string
	effort        string
	modelValueMap map[string]string
	lastUsed      time.Time
	diskMtime     time.Time
}

type acpClientSpec struct {
	Key            string
	TurnScope      string
	ProviderID     string
	DisplayName    string
	Bin            string
	Args           []string
	EffortConfigID string
	DiskMtimeFn    func(sessionID string) time.Time
}

type agyACPClient struct {
	providerID     string
	displayName    string
	bin            string
	args           []string
	effortConfigID string
	diskMtimeFn    func(sessionID string) time.Time

	mu      sync.Mutex
	cmd     *exec.Cmd
	stdin   io.WriteCloser
	writeMu sync.Mutex
	nextID  atomic.Int64

	pendingMu     sync.Mutex
	pending       map[int64]chan acpRPCMsg
	pendingClosed bool

	// Ownership spans processes using the same data root. Approval routing
	// stays client-local so the other process can never approve this turn.
	sharedTurns *sync.Map
	nativeTurns sync.Map
	subMu       sync.RWMutex
	subs        map[string]func(acpRPCMsg)

	loadedMu sync.Mutex
	loaded   map[string]*agyLoadedSession
	inFlight map[string]chan struct{}

	lastActive        time.Time
	pinned            bool
	preferSessionLoad atomic.Bool
}

var (
	acpPoolMu     sync.Mutex
	acpPool       = make(map[string]*agyACPClient)
	acpTurnScopes = make(map[string]*sync.Map)
)

func getACPClient(spec acpClientSpec) *agyACPClient {
	acpPoolMu.Lock()
	defer acpPoolMu.Unlock()
	if c, ok := acpPool[spec.Key]; ok {
		return c
	}
	if spec.EffortConfigID == "" {
		spec.EffortConfigID = "thought_level"
	}
	if spec.DisplayName == "" {
		spec.DisplayName = spec.ProviderID
	}
	c := &agyACPClient{
		providerID:     spec.ProviderID,
		displayName:    spec.DisplayName,
		bin:            spec.Bin,
		args:           append([]string(nil), spec.Args...),
		effortConfigID: spec.EffortConfigID,
		diskMtimeFn:    spec.DiskMtimeFn,
		pending:        make(map[int64]chan acpRPCMsg),
		subs:           make(map[string]func(acpRPCMsg)),
		loaded:         make(map[string]*agyLoadedSession),
		inFlight:       make(map[string]chan struct{}),
		lastActive:     time.Now(),
	}
	if spec.TurnScope != "" {
		if acpTurnScopes[spec.TurnScope] == nil {
			acpTurnScopes[spec.TurnScope] = &sync.Map{}
		}
		c.sharedTurns = acpTurnScopes[spec.TurnScope]
	}
	acpPool[spec.Key] = c
	return c
}

func agyDiskMtime(appDataDir, sessionID string) time.Time {
	sid := strings.TrimSpace(sessionID)
	if sid == "" {
		return time.Time{}
	}
	home, err := os.UserHomeDir()
	if err != nil || home == "" {
		return time.Time{}
	}
	base := filepath.Join(home, ".gemini", appDataDir)
	paths := []string{
		filepath.Join(base, "conversations", sid+".pb"),
		filepath.Join(base, "brain", sid, ".system_generated", "logs", "transcript.jsonl"),
	}
	var latest time.Time
	for _, p := range paths {
		if fi, err := os.Stat(p); err == nil && fi.ModTime().After(latest) {
			latest = fi.ModTime()
		}
	}
	return latest
}

func (c *agyACPClient) probeSessionDiskMtime(sessionID string) time.Time {
	if c.diskMtimeFn == nil {
		return time.Time{}
	}
	return c.diskMtimeFn(sessionID)
}

func (c *agyACPClient) isSessionDiskStale(sessionID string, cached *agyLoadedSession) bool {
	if cached == nil || cached.diskMtime.IsZero() {
		return false
	}
	// Ignore our own async post-turn .pb flush within the short cooldown window.
	if !cached.lastUsed.IsZero() && time.Since(cached.lastUsed) < 6*time.Second {
		return false
	}
	nowMtime := c.probeSessionDiskMtime(sessionID)
	return !nowMtime.IsZero() && nowMtime.After(cached.diskMtime)
}

func getAgyACPClient(bin, appDataDir string) *agyACPClient {
	return getACPClient(acpClientSpec{
		Key:            "antigravity|" + bin + "|" + appDataDir,
		TurnScope:      "antigravity|" + appDataDir,
		ProviderID:     "antigravity",
		DisplayName:    "Antigravity",
		Bin:            bin,
		Args:           []string{"acp", "--app-data-dir", appDataDir, "--dangerously-skip-permissions", "--stdio"},
		EffortConfigID: "thought_level",
		DiskMtimeFn:    func(sid string) time.Time { return agyDiskMtime(appDataDir, sid) },
	})
}

// getAgyReadonlyACPClient omits --dangerously-skip-permissions so every write or
// command triggers session/request_permission and is strictly rejected in readonly mode.
func getAgyReadonlyACPClient(bin, appDataDir string) *agyACPClient {
	return getACPClient(acpClientSpec{
		Key:            "antigravity-ro|" + bin + "|" + appDataDir,
		TurnScope:      "antigravity|" + appDataDir,
		ProviderID:     "antigravity",
		DisplayName:    "Antigravity (Readonly)",
		Bin:            bin,
		Args:           []string{"acp", "--app-data-dir", appDataDir, "--stdio"},
		EffortConfigID: "thought_level",
		DiskMtimeFn:    func(sid string) time.Time { return agyDiskMtime(appDataDir, sid) },
	})
}

func getDshACPClient(bin string) *agyACPClient {
	return getACPClient(acpClientSpec{
		Key:            "dsh|" + bin,
		ProviderID:     "dsh",
		DisplayName:    "DeepSeek Harness",
		Bin:            bin,
		Args:           []string{"--profile", "acp"},
		EffortConfigID: "reasoning_effort",
	})
}

func (c *agyACPClient) ensureStarted(ctx context.Context) error {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.cmd != nil && c.cmd.Process != nil && c.stdin != nil {
		return nil
	}
	RefreshProcessPath()
	cmd := procutil.HideWindow(exec.Command(c.bin, c.args...))
	stdin, err := cmd.StdinPipe()
	if err != nil {
		return err
	}
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return err
	}
	stderrBuf := newTailBuffer(2048)
	cmd.Stderr = stderrBuf
	if err := cmd.Start(); err != nil {
		return err
	}
	c.cmd = cmd
	c.stdin = stdin
	c.pendingMu.Lock()
	c.pendingClosed = false
	c.pendingMu.Unlock()
	go c.readLoop(cmd, stdout)

	initCtx, initCancel := context.WithTimeout(ctx, 20*time.Second)
	defer initCancel()
	_, err = c.callLocked(initCtx, "initialize", map[string]any{
		"protocolVersion":    1,
		"clientCapabilities": map[string]any{},
		"clientInfo":         map[string]any{"name": "meshdesk", "version": "0.12.5"},
	})
	if err != nil {
		procCmd := c.cmd
		c.resetLocked()
		if procCmd != nil {
			done := make(chan struct{})
			go func() {
				_ = procCmd.Wait()
				close(done)
			}()
			select {
			case <-done:
			case <-time.After(300 * time.Millisecond):
			}
		}
		if detail := stderrBuf.String(); detail != "" {
			return fmt.Errorf("%s acp initialize failed: %w (%s)", c.providerID, err, detail)
		}
		return fmt.Errorf("%s acp initialize failed: %w", c.providerID, err)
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
		if err := procutil.KillProcessTree(c.cmd.Process.Pid); err != nil {
			_ = c.cmd.Process.Kill()
		}
	}
	c.cmd = nil
	c.loadedMu.Lock()
	clear(c.loaded)
	c.loadedMu.Unlock()
}

func (c *agyACPClient) isRunning() (bool, int) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.cmd != nil && c.cmd.Process != nil && c.stdin != nil {
		return true, c.cmd.Process.Pid
	}
	return false, 0
}

func (c *agyACPClient) setPinned(v bool) {
	c.mu.Lock()
	c.pinned = v
	c.lastActive = time.Now()
	c.mu.Unlock()
}

func (c *agyACPClient) touch() {
	c.mu.Lock()
	c.lastActive = time.Now()
	c.mu.Unlock()
}

type acpApprovalTurn struct {
	ctx      context.Context
	readOnly bool
	approve  ApprovalHandler
}

func (c *agyACPClient) reapIfIdle(maxIdle time.Duration) {
	c.subMu.RLock()
	activeSubs := len(c.subs)
	c.subMu.RUnlock()
	if activeSubs > 0 {
		return
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.pinned || c.cmd == nil || c.cmd.Process == nil {
		return
	}
	if time.Since(c.lastActive) >= maxIdle {
		c.resetLocked()
	}
}

func (c *agyACPClient) shutdown() {
	c.mu.Lock()
	c.pinned = false
	c.resetLocked()
	c.mu.Unlock()
}

// ShutdownAll terminates all persistent ACP and Codex app-server subprocesses.
func ShutdownAll() {
	stopDaemonSupervisors()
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
	if c.pendingClosed {
		c.pendingMu.Unlock()
		return nil, fmt.Errorf("acp connection closed")
	}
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
	readJSONLines(r, func(line string) {
		var msg acpRPCMsg
		if json.Unmarshal([]byte(line), &msg) != nil {
			return
		}
		// Server-initiated request (has both id and method), e.g. session/request_permission
		if len(msg.ID) > 0 && msg.Method != "" {
			go c.handleServerRequest(msg)
			return
		}
		// Response to our client request
		if len(msg.ID) > 0 && msg.Method == "" {
			var id int64
			if json.Unmarshal(msg.ID, &id) == nil {
				c.pendingMu.Lock()
				ch, ok := c.pending[id]
				if ok {
					delete(c.pending, id)
					select {
					case ch <- msg:
					default:
					}
				}
				c.pendingMu.Unlock()
			}
			return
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
	})
	_ = cmd.Wait()
	// Unblock any waiter (including initialize inside ensureStarted holding c.mu)
	// BEFORE acquiring c.mu so an early process exit never deadlocks until timeout.
	c.pendingMu.Lock()
	c.pendingClosed = true
	for id, ch := range c.pending {
		close(ch)
		delete(c.pending, id)
	}
	c.pendingMu.Unlock()
	c.mu.Lock()
	if c.cmd == cmd {
		c.resetLocked()
	}
	c.mu.Unlock()
}

func (c *agyACPClient) handleServerRequest(msg acpRPCMsg) {
	if msg.Method == "session/request_permission" {
		var p struct {
			SessionID string `json:"sessionId"`
			ToolCall  struct {
				Title    string          `json:"title"`
				Kind     string          `json:"kind"`
				RawInput json.RawMessage `json:"rawInput"`
			} `json:"toolCall"`
			Options []struct {
				OptionID string `json:"optionId"`
				Kind     string `json:"kind"`
			} `json:"options"`
		}
		_ = json.Unmarshal(msg.Params, &p)
		allowOpt, rejectOpt := "", ""
		for _, opt := range p.Options {
			k := strings.ToLower(opt.Kind)
			if allowOpt == "" && strings.Contains(k, "allow") {
				allowOpt = opt.OptionID
			}
			if rejectOpt == "" && (strings.Contains(k, "reject") || strings.Contains(k, "deny")) {
				rejectOpt = opt.OptionID
			}
		}
		if allowOpt == "" && len(p.Options) > 0 {
			allowOpt = p.Options[0].OptionID
		}
		replyOutcome := func(approved bool) {
			chosen := allowOpt
			if !approved {
				chosen = rejectOpt
			}
			if chosen == "" {
				_ = c.sendJSON(map[string]any{
					"jsonrpc": "2.0",
					"id":      json.RawMessage(msg.ID),
					"result":  map[string]any{"outcome": map[string]any{"outcome": "cancelled"}},
				})
				return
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
		}

		// Enforce session-level readonly sandbox (e.g. text/review apps): reject all writes & commands.
		value, _ := c.nativeTurns.Load(p.SessionID)
		owner, active := value.(*acpApprovalTurn)
		if !active || owner.readOnly || owner.ctx.Err() != nil {
			replyOutcome(false)
			return
		}

		inspectText := strings.TrimSpace(p.ToolCall.Title + " " + string(p.ToolCall.RawInput))
		if matched, level, reason := EvaluateHighRisk(inspectText); matched {
			handler := owner.approve
			if handler == nil {
				handler = getACPApprovalHandler()
			}
			if handler != nil {
				go func() {
					ctx, cancel := context.WithTimeout(owner.ctx, 5*time.Minute)
					defer cancel()
					ok, err := handler(ctx, ApprovalPrompt{
						SessionID:  p.SessionID,
						ProviderID: c.providerID,
						Title:      p.ToolCall.Title,
						Reason:     reason,
						Command:    inspectText,
						RiskLevel:  level,
					})
					// A late approval is scoped to this exact turn, including
					// its data root and binding. It cannot authorize a successor.
					current, _ := c.nativeTurns.Load(p.SessionID)
					replyOutcome(err == nil && ok && ctx.Err() == nil && current == owner)
				}()
				return
			}
			replyOutcome(false)
			return
		}
		replyOutcome(true)
		return
	}
	_ = c.sendJSON(map[string]any{
		"jsonrpc": "2.0",
		"id":      json.RawMessage(msg.ID),
		"error":   map[string]any{"code": -32601, "message": "method not supported"},
	})
}

func parseACPConfigState(raw json.RawMessage) (model, effort string, modelMap map[string]string) {
	var res struct {
		ConfigOptions []struct {
			ID           string          `json:"id"`
			Category     string          `json:"category"`
			CurrentValue string          `json:"currentValue"`
			Options      json.RawMessage `json:"options"`
		} `json:"configOptions"`
	}
	if json.Unmarshal(raw, &res) != nil {
		return "", "", nil
	}
	modelMap = make(map[string]string)
	for _, opt := range res.ConfigOptions {
		switch {
		case opt.ID == "model" || opt.Category == "model":
			model = opt.CurrentValue
			collectACPModelValues(opt.Options, modelMap)
		case opt.ID == "thought_level" || opt.ID == "reasoning_effort" || opt.Category == "thought_level":
			effort = opt.CurrentValue
		}
	}
	return model, effort, modelMap
}

func collectACPModelValues(raw json.RawMessage, out map[string]string) {
	var entries []struct {
		Value   string          `json:"value"`
		Name    string          `json:"name"`
		Options json.RawMessage `json:"options"`
	}
	if json.Unmarshal(raw, &entries) != nil {
		return
	}
	for _, e := range entries {
		if len(e.Options) > 0 {
			collectACPModelValues(e.Options, out)
		}
		if e.Value == "" {
			continue
		}
		out[e.Value] = e.Value
		if e.Name != "" {
			out[strings.ToLower(e.Name)] = e.Value
		}
		// Unwrap JSON-array model values like `["deepseek-official","deepseek-flash"]`.
		var tuple []string
		if strings.HasPrefix(e.Value, "[") && json.Unmarshal([]byte(e.Value), &tuple) == nil && len(tuple) > 0 {
			shortID := tuple[len(tuple)-1]
			if shortID != "" {
				out[strings.ToLower(shortID)] = e.Value
			}
		}
	}
}

func resolveACPModelValue(st *agyLoadedSession, want string) string {
	want = strings.TrimSpace(want)
	if want == "" || st == nil || len(st.modelValueMap) == 0 {
		return want
	}
	if v, ok := st.modelValueMap[want]; ok {
		return v
	}
	if v, ok := st.modelValueMap[strings.ToLower(want)]; ok {
		return v
	}
	return want
}

func (c *agyACPClient) resumeSingleFlight(ctx context.Context, sessionID, cwd string, emit func(StreamEvent)) (*agyLoadedSession, error) {
	if strings.TrimSpace(cwd) == "" {
		cwd, _ = os.Getwd()
	}
	for {
		c.loadedMu.Lock()
		if cached := c.loaded[sessionID]; cached != nil {
			if cached.cwd != "" && cached.cwd != cwd {
				c.loadedMu.Unlock()
				return nil, fmt.Errorf("该智能体会话已绑定其他项目，请重新选择会话")
			}
			if !c.isSessionDiskStale(sessionID, cached) {
				cached.lastUsed = time.Now()
				c.loadedMu.Unlock()
				return cached, nil
			}
			if emit == nil {
				// Passive WarmSession must never tear down an active ACP process.
				c.loadedMu.Unlock()
				return cached, nil
			}
			delete(c.loaded, sessionID)
			c.loadedMu.Unlock()
			emit(StreamEvent{Type: "status", Text: fmt.Sprintf("检测到 PC 端已更新 %s 会话，正在重载最新磁盘上下文防覆盖...", c.displayName)})
			c.subMu.RLock()
			busySubs := len(c.subs)
			c.subMu.RUnlock()
			if busySubs == 0 {
				c.mu.Lock()
				c.resetLocked()
				c.mu.Unlock()
			}
			continue
		}
		if waitCh, busy := c.inFlight[sessionID]; busy {
			c.loadedMu.Unlock()
			if emit != nil {
				emit(StreamEvent{Type: "status", Text: fmt.Sprintf("正在复用预热中的 %s 会话...", c.displayName)})
			}
			select {
			case <-waitCh:
				continue
			case <-ctx.Done():
				return nil, ctx.Err()
			}
		}
		doneCh := make(chan struct{})
		c.inFlight[sessionID] = doneCh
		c.loadedMu.Unlock()

		if emit != nil {
			emit(StreamEvent{Type: "status", Text: fmt.Sprintf("正在连接原 %s 会话...", c.displayName)})
		}
		params := map[string]any{
			"sessionId":  sessionID,
			"cwd":        cwd,
			"mcpServers": []any{},
		}
		var res json.RawMessage
		var err error
		if c.preferSessionLoad.Load() {
			res, err = c.call(ctx, "session/load", params)
		} else {
			res, err = c.call(ctx, "session/resume", params)
			if err != nil && isACPMethodUnsupported(err) {
				if loadRes, lerr := c.call(ctx, "session/load", params); lerr == nil {
					c.preferSessionLoad.Store(true)
					res, err = loadRes, nil
				} else {
					err = lerr
				}
			}
		}
		var st *agyLoadedSession
		if err == nil {
			var resumed struct {
				SessionID string `json:"sessionId"`
			}
			if json.Unmarshal(res, &resumed) == nil && resumed.SessionID != "" && resumed.SessionID != sessionID {
				err = fmt.Errorf("智能体返回了不同会话编号，请重新选择会话")
			}
		}
		if err == nil {
			m, eff, mmap := parseACPConfigState(res)
			st = &agyLoadedSession{cwd: cwd,
				model:         m,
				effort:        eff,
				modelValueMap: mmap,
				lastUsed:      time.Now(),
				diskMtime:     c.probeSessionDiskMtime(sessionID),
			}
		}
		c.loadedMu.Lock()
		if st != nil {
			c.loaded[sessionID] = st
		}
		delete(c.inFlight, sessionID)
		close(doneCh)
		c.loadedMu.Unlock()
		if err != nil {
			return nil, err
		}
		return st, nil
	}
}

func (c *agyACPClient) warmSession(ctx context.Context, sessionID, cwd string) {
	sessionID = strings.TrimSpace(sessionID)
	if sessionID == "" {
		return
	}
	_, _ = c.resumeSingleFlight(ctx, sessionID, cwd, nil)
}

func (c *agyACPClient) ensureSession(ctx context.Context, sessionID, cwd string, emit func(StreamEvent)) (string, *agyLoadedSession, error) {
	if sessionID != "" {
		st, err := c.resumeSingleFlight(ctx, sessionID, cwd, emit)
		if err != nil {
			return "", nil, err
		}
		return sessionID, st, nil
	}
	emit(StreamEvent{Type: "status", Text: fmt.Sprintf("正在创建 %s 会话...", c.displayName)})
	res, err := c.call(ctx, "session/new", map[string]any{
		"cwd":        cwd,
		"mcpServers": []any{},
	})
	if err != nil {
		return "", nil, err
	}
	var created struct {
		SessionID string `json:"sessionId"`
	}
	if json.Unmarshal(res, &created) != nil || created.SessionID == "" {
		return "", nil, fmt.Errorf("acp session/new returned empty sessionId")
	}
	m, eff, mmap := parseACPConfigState(res)
	st := &agyLoadedSession{cwd: cwd, model: m, effort: eff, modelValueMap: mmap, lastUsed: time.Now()}
	c.loadedMu.Lock()
	if c.loaded[created.SessionID] != nil {
		c.loadedMu.Unlock()
		return "", nil, fmt.Errorf("智能体返回已存在的会话编号，请重新创建会话")
	}
	c.loaded[created.SessionID] = st
	c.loadedMu.Unlock()
	return created.SessionID, st, nil
}

// Provider callbacks carry only a native id. Never replace the owner of
// a live subscription, even across multiple Bridge entry points.
func reserveNativeTurn[T comparable](turns *sync.Map, id string, owner T) (func(), error) {
	if _, busy := turns.LoadOrStore(id, owner); busy {
		return nil, fmt.Errorf("该智能体会话已在运行，请等待当前任务结束")
	}
	return func() { turns.CompareAndDelete(id, owner) }, nil
}

func (c *agyACPClient) reserveTurn(id string, owner *acpApprovalTurn) (func(), error) {
	if c.sharedTurns == nil {
		return reserveNativeTurn(&c.nativeTurns, id, owner)
	}
	drop, err := reserveNativeTurn(c.sharedTurns, id, owner)
	if err != nil {
		return nil, err
	}
	release, err := reserveNativeTurn(&c.nativeTurns, id, owner)
	if err != nil {
		drop()
		return nil, err
	}
	return func() {
		release()
		drop()
	}, nil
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

	c.touch()
	approvalCtx, endApprovals := context.WithCancel(ctx)
	defer endApprovals()
	owner := &acpApprovalTurn{ctx: approvalCtx, readOnly: strings.EqualFold(strings.TrimSpace(req.PermissionMode), "readonly"), approve: req.Approve}
	requested := strings.TrimSpace(req.RemoteSessionID)
	if requested != "" {
		release, err := c.reserveTurn(requested, owner)
		if err != nil {
			return TurnResult{}, err
		}
		defer release()
	}
	sessionID, loaded, err := c.ensureSession(ctx, requested, cwd, emit)
	if err != nil {
		return TurnResult{}, err
	}
	if err := ctx.Err(); err != nil {
		return TurnResult{}, err
	}
	if sessionID != requested {
		release, err := c.reserveTurn(sessionID, owner)
		if err != nil {
			return TurnResult{}, err
		}
		defer release()
		// Publish a newly allocated native ID only after both ownership
		// checks succeed. Binding it can cancel the turn on a conflict.
		emit(StreamEvent{Type: "session", RemoteSessionID: sessionID})
		if err := ctx.Err(); err != nil {
			return TurnResult{}, err
		}
	}
	defer func() {
		c.touch()
		if mtime := c.probeSessionDiskMtime(sessionID); !mtime.IsZero() {
			c.loadedMu.Lock()
			if st := c.loaded[sessionID]; st != nil {
				st.diskMtime = mtime
			}
			c.loadedMu.Unlock()
		}
	}()

	// Only push model / thought_level config changes when they actually differ from active session state
	baseModel := strings.TrimSpace(req.Model)
	wantModel := ""
	wantEffort := normalizeEffort(req.ReasoningEffort)
	if baseModel != "" && !strings.HasPrefix(baseModel, "MODEL_") {
		bID, _, sufEff := splitEffortSuffix(baseModel, "")
		wantModel = bID
		if wantEffort == "" {
			wantEffort = sufEff
		}
	}
	resolvedModel := resolveACPModelValue(loaded, wantModel)
	if resolvedModel != "" && resolvedModel != loaded.model {
		if _, cerr := c.call(ctx, "session/set_config_option", map[string]any{
			"sessionId": sessionID,
			"configId":  "model",
			"value":     resolvedModel,
		}); cerr == nil {
			c.loadedMu.Lock()
			loaded.model = resolvedModel
			c.loadedMu.Unlock()
		}
	}
	if wantEffort != "" && wantEffort != loaded.effort {
		if _, cerr := c.call(ctx, "session/set_config_option", map[string]any{
			"sessionId": sessionID,
			"configId":  c.effortConfigID,
			"value":     wantEffort,
		}); cerr == nil {
			c.loadedMu.Lock()
			loaded.effort = wantEffort
			c.loadedMu.Unlock()
		}
	}

	var (
		textMu   sync.Mutex
		fullText strings.Builder
		seenTool = make(map[string]struct{})
		lastTool string
	)
	c.subMu.Lock()
	c.subs[sessionID] = func(msg acpRPCMsg) {
		handleACPUpdate(msg.Params, &textMu, &fullText, seenTool, &lastTool, emit)
	}
	c.subMu.Unlock()
	defer func() {
		c.subMu.Lock()
		delete(c.subs, sessionID)
		c.subMu.Unlock()
	}()

	emit(StreamEvent{Type: "status", Text: fmt.Sprintf("%s 正在思考...", c.displayName)})
	// Do not let a delayed cancel from a prior turn target its successor.
	cancelDone := make(chan struct{})
	stopCancel := context.AfterFunc(ctx, func() {
		defer close(cancelDone)
		c.subMu.RLock()
		sid := sessionID
		c.subMu.RUnlock()
		_ = c.sendJSON(map[string]any{"jsonrpc": "2.0", "method": "session/cancel", "params": map[string]any{"sessionId": sid}})
	})
	defer func() {
		if !stopCancel() {
			<-cancelDone
		}
	}()

	_, err = c.call(ctx, "session/prompt", map[string]any{
		"sessionId": sessionID,
		"prompt": []map[string]any{
			{"type": "text", "text": req.Prompt},
		},
	})
	if err != nil && ctx.Err() == nil && isTrajectoryNotFound(err) {
		c.loadedMu.Lock()
		delete(c.loaded, sessionID)
		c.loadedMu.Unlock()
		if _, _, rerr := c.ensureSession(ctx, sessionID, cwd, emit); rerr == nil {
			_, err = c.call(ctx, "session/prompt", map[string]any{
				"sessionId": sessionID,
				"prompt": []map[string]any{
					{"type": "text", "text": req.Prompt},
				},
			})
		}
	} else if err != nil && ctx.Err() == nil && isACPTransportClosed(err) {
		textMu.Lock()
		noOutput := fullText.Len() == 0
		textMu.Unlock()
		if noOutput {
			emit(StreamEvent{Type: "status", Text: fmt.Sprintf("%s 进程断开，正在自动恢复会话...", c.displayName)})
			c.mu.Lock()
			c.resetLocked()
			c.mu.Unlock()
			if newSID, _, rerr := c.ensureSession(ctx, sessionID, cwd, emit); rerr == nil {
				if newSID != sessionID {
					return TurnResult{}, fmt.Errorf("会话恢复后编号不一致，已停止发送")
				}
				_, err = c.call(ctx, "session/prompt", map[string]any{
					"sessionId": sessionID,
					"prompt": []map[string]any{
						{"type": "text", "text": req.Prompt},
					},
				})
			}
		}
	}
	textMu.Lock()
	out := strings.TrimSpace(fullText.String())
	textMu.Unlock()
	if err != nil {
		return TurnResult{AssistantText: out, RemoteSessionID: sessionID}, err
	}
	return TurnResult{AssistantText: out, RemoteSessionID: sessionID}, nil
}

func normalizeACPToolTitle(raw string) string {
	s := strings.TrimSpace(raw)
	// Normalize "/e:/path" -> "e:/path" so tool_call and tool_call_update deduplicate cleanly.
	if strings.HasPrefix(s, "File /") && len(s) > 8 && s[7] == ':' {
		s = "File " + s[6:]
	}
	return s
}

func handleACPUpdate(
	raw json.RawMessage,
	textMu *sync.Mutex,
	fullText *strings.Builder,
	seenTool map[string]struct{},
	lastTool *string,
	emit func(StreamEvent),
) {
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
		if content, ok := p.Update["content"].(map[string]any); ok {
			if txt, _ := content["text"].(string); txt != "" {
				emit(StreamEvent{Type: "thought", Text: txt})
				return
			}
		}
		emit(StreamEvent{Type: "status", Text: "正在深度推理..."})
	case "tool_call", "tool_call_update":
		title := normalizeACPToolTitle(fmt.Sprint(p.Update["title"]))
		if p.Update["title"] == nil {
			title = ""
		}
		name, _ := p.Update["kind"].(string)
		if name == "" {
			name = "tool"
		}
		if title == "" {
			return
		}
		callID, _ := p.Update["toolCallId"].(string)
		sig := name + "|" + title
		textMu.Lock()
		dup := false
		if callID != "" && seenTool != nil {
			if _, ok := seenTool[callID]; ok {
				dup = true
			} else {
				seenTool[callID] = struct{}{}
			}
		}
		if !dup && lastTool != nil && *lastTool == sig {
			dup = true
		} else if !dup && lastTool != nil {
			*lastTool = sig
		}
		textMu.Unlock()
		if !dup {
			emit(StreamEvent{Type: "tool", ToolName: name, Text: title})
		}
	}
}

func isACPMethodUnsupported(err error) bool {
	if err == nil {
		return false
	}
	msg := strings.ToLower(err.Error())
	return strings.Contains(msg, "-32601") ||
		strings.Contains(msg, "method not found") ||
		strings.Contains(msg, "not supported") ||
		strings.Contains(msg, "unknown method")
}

func isACPTransportClosed(err error) bool {
	if err == nil {
		return false
	}
	msg := strings.ToLower(err.Error())
	return strings.Contains(msg, "acp connection closed") ||
		strings.Contains(msg, "acp stdin closed") ||
		strings.Contains(msg, "broken pipe") ||
		strings.Contains(msg, "pipe has been ended")
}
