package provider

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"strings"
	"sync"
	"sync/atomic"
	"time"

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

	// mu serializes startup/reset. Changes to cmd also take writeMu and
	// pendingMu, so readers and writers can check ownership independently.
	mu      sync.Mutex
	cmd     *exec.Cmd
	stdin   io.WriteCloser
	writeMu sync.Mutex
	nextID  atomic.Int64

	pendingMu     sync.Mutex
	pending       map[int64]chan codexRPCMsg
	lateStops     map[int64]string           // cancelled turn/start RPC id -> reserved thread, current process only
	stopGuards    map[string]*codexStopGuard // by thread, protected by pendingMu
	pendingClosed bool
	exited        chan struct{}

	nativeTurns sync.Map
	approvals   sync.Map // thread id -> *codexApprovalTurn, only while turn/start is active
	subMu       sync.RWMutex
	subs        map[string]func(method string, params json.RawMessage)

	loadedMu    sync.Mutex
	loaded      map[string]*codexLoadedThread
	activeTurns map[string]int
	// Includes callers still starting/resuming, before a thread ID is known.
	turnUsers int
}

var (
	codexServerMu     sync.Mutex
	codexServerClient *codexAppServerClient

	ErrCodexStopUnconfirmed = errors.New("尚未确认 Codex 任务已结束，请先核对原生会话")
	ErrCodexInterrupted     = errors.New("Codex 任务已中断")
)

// Cancellation can race a successful turn/start. Give the original process a
// bounded chance to identify the turn, then to confirm its termination.
const codexStopGrace = 1500 * time.Millisecond

func codexRuntimeStatus() (bool, int) {
	codexServerMu.Lock()
	c := codexServerClient
	codexServerMu.Unlock()
	if c == nil {
		return false, 0
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.cmd != nil && c.cmd.Process != nil && c.stdin != nil {
		return true, c.cmd.Process.Pid
	}
	return false, 0
}

func getCodexAppServerClient(bin string) *codexAppServerClient {
	codexServerMu.Lock()
	defer codexServerMu.Unlock()
	if codexServerClient != nil && codexServerClient.bin == bin {
		return codexServerClient
	}
	codexServerClient = &codexAppServerClient{
		bin:         bin,
		pending:     make(map[int64]chan codexRPCMsg),
		subs:        make(map[string]func(string, json.RawMessage)),
		loaded:      make(map[string]*codexLoadedThread),
		activeTurns: make(map[string]int),
	}
	return codexServerClient
}

func (c *codexAppServerClient) ensureStarted(ctx context.Context) error {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.cmd != nil && c.cmd.Process != nil && c.stdin != nil {
		return nil
	}
	RefreshProcessPath()
	cmd := procutil.HideWindow(exec.Command(c.bin, "app-server"))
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
	// A command identifies one generation. Publish it together with its
	// writer and waiters; the reader must never wait for mu during initialize.
	c.writeMu.Lock()
	c.pendingMu.Lock()
	c.cmd = cmd
	c.stdin = stdin
	c.exited = make(chan struct{})
	c.pendingClosed = false
	c.pendingMu.Unlock()
	c.writeMu.Unlock()
	go c.readLoop(cmd, stdout)

	_, err = c.call(ctx, cmd, "initialize", map[string]any{
		"clientInfo": map[string]any{
			"name":    "meshdesk",
			"version": "0.10.8",
		},
	})
	if err != nil {
		c.resetLocked()
		if detail := stderrBuf.String(); detail != "" {
			return fmt.Errorf("codex app-server initialize failed: %w (%s)", err, detail)
		}
		return fmt.Errorf("codex app-server initialize failed: %w", err)
	}
	_ = c.sendJSON(cmd, map[string]any{
		"jsonrpc": "2.0",
		"method":  "initialized",
	})
	return nil
}

func (c *codexAppServerClient) resetLocked() {
	c.writeMu.Lock()
	c.pendingMu.Lock()
	cmd := c.cmd
	reaped := c.pendingClosed
	c.cmd = nil
	c.closeWaitersLocked()
	clear(c.lateStops)
	c.pendingMu.Unlock()
	if c.stdin != nil {
		_ = c.stdin.Close()
		c.stdin = nil
	}
	c.writeMu.Unlock()
	if !reaped && cmd != nil && cmd.Process != nil {
		if err := procutil.KillProcessTree(cmd.Process.Pid); err != nil {
			_ = cmd.Process.Kill()
		}
	}
	c.loadedMu.Lock()
	clear(c.loaded)
	c.loadedMu.Unlock()
}

// Called under pendingMu, before the next process can publish its waiters.
func (c *codexAppServerClient) closeWaitersLocked() {
	if c.pendingClosed {
		return
	}
	c.pendingClosed = true
	if c.exited != nil {
		close(c.exited)
	}
	for id, ch := range c.pending {
		close(ch)
		delete(c.pending, id)
	}
}

func (c *codexAppServerClient) process() (*exec.Cmd, <-chan struct{}) {
	c.pendingMu.Lock()
	defer c.pendingMu.Unlock()
	return c.cmd, c.exited
}

func (c *codexAppServerClient) releaseIfIdle() {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.cmd == nil {
		return
	}
	c.loadedMu.Lock()
	idle := c.turnUsers == 0 && len(c.activeTurns) == 0 && len(c.loaded) == 0
	c.loadedMu.Unlock()
	if idle {
		c.resetLocked()
	}
}

// releaseThreadAfterTurn unsubscribes threadID immediately when its turn finishes and
// stops the idle app-server process once no active turns remain, so Codex Desktop never
// hits "already has an active writer / 已在另一个应用中打开".
func (c *codexAppServerClient) releaseThreadAfterTurn(cmd *exec.Cmd, threadID string) {
	c.loadedMu.Lock()
	if c.activeTurns[threadID] <= 1 {
		delete(c.activeTurns, threadID)
	} else {
		c.activeTurns[threadID]--
	}
	stillBusy := c.activeTurns[threadID] > 0
	if !stillBusy {
		delete(c.loaded, threadID)
	}
	c.loadedMu.Unlock()

	if stillBusy {
		return
	}
	if threadID != "" && cmd != nil {
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
		_, _ = c.call(ctx, cmd, "thread/unsubscribe", map[string]any{"threadId": threadID})
		cancel()
	}
	c.releaseIfIdle()
}

func (c *codexAppServerClient) reapIdleThreads(maxIdle time.Duration) {
	now := time.Now()
	cmd, _ := c.process()
	c.loadedMu.Lock()
	var stale []string
	for tid, st := range c.loaded {
		if c.activeTurns[tid] == 0 && st != nil && now.Sub(st.lastUsed) > maxIdle {
			stale = append(stale, tid)
			delete(c.loaded, tid)
		}
	}
	c.loadedMu.Unlock()
	for _, tid := range stale {
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
		_, _ = c.call(ctx, cmd, "thread/unsubscribe", map[string]any{"threadId": tid})
		cancel()
	}
	c.releaseIfIdle()
}

func shutdownCodexAppServer() {
	codexServerMu.Lock()
	c := codexServerClient
	codexServerMu.Unlock()
	if c == nil {
		return
	}
	c.mu.Lock()
	c.resetLocked()
	c.mu.Unlock()
}

func (c *codexAppServerClient) sendJSON(cmd *exec.Cmd, v any) error {
	raw, err := json.Marshal(v)
	if err != nil {
		return err
	}
	raw = append(raw, '\n')
	c.writeMu.Lock()
	defer c.writeMu.Unlock()
	if c.stdin == nil || cmd == nil || cmd != c.cmd {
		return fmt.Errorf("codex app-server stdin closed")
	}
	_, err = c.stdin.Write(raw)
	return err
}

func (c *codexAppServerClient) call(ctx context.Context, cmd *exec.Cmd, method string, params any) (json.RawMessage, error) {
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	id := c.nextID.Add(1)
	ch := make(chan codexRPCMsg, 1)
	c.pendingMu.Lock()
	if cmd == nil || cmd != c.cmd || c.pendingClosed {
		c.pendingMu.Unlock()
		return nil, fmt.Errorf("codex app-server connection closed")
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
	if err := c.sendJSON(cmd, req); err != nil {
		return nil, err
	}
	var resp codexRPCMsg
	var ok bool
	select {
	case <-ctx.Done():
		if method != "turn/start" {
			return nil, ctx.Err()
		}
		// Keep this exact RPC waiter registered. A notification alone cannot
		// tell us which turn was started and must never be used to stop one.
		select {
		case resp, ok = <-ch:
		case <-time.After(codexStopGrace):
			// A shared app-server may reply even after unsubscribe starts.
			// Under the same lock as readLoop, drain a raced acknowledgement
			// or hand off its RPC id without retaining a waiting goroutine.
			c.pendingMu.Lock()
			select {
			case resp, ok = <-ch:
				c.pendingMu.Unlock()
			default:
				delete(c.pending, id)
				fields, _ := params.(map[string]any)
				thread, _ := fields["threadId"].(string)
				if thread != "" && c.cmd == cmd && !c.pendingClosed {
					if c.lateStops == nil {
						c.lateStops = make(map[int64]string)
					}
					c.lateStops[id] = thread
				}
				c.pendingMu.Unlock()
				return nil, fmt.Errorf("%w: %w", ErrCodexStopUnconfirmed, ctx.Err())
			}
		}
	case resp, ok = <-ch:
	}
	if !ok {
		if method == "turn/start" && ctx.Err() != nil {
			return nil, fmt.Errorf("%w: %w", ErrCodexStopUnconfirmed, ctx.Err())
		}
		return nil, fmt.Errorf("codex app-server connection closed")
	}
	if resp.Error != nil {
		return nil, fmt.Errorf("codex error (%d): %s", resp.Error.Code, resp.Error.Message)
	}
	return resp.Result, nil
}

func (c *codexAppServerClient) readLoop(cmd *exec.Cmd, r io.Reader) {
	readJSONLines(r, func(line string) {
		var msg codexRPCMsg
		if json.Unmarshal([]byte(line), &msg) != nil {
			return
		}
		if len(msg.ID) > 0 && msg.Method != "" {
			active, _ := c.approvals.Load(extractThreadID(msg.Params))
			turn, _ := active.(*codexApprovalTurn)
			if current, _ := c.process(); cmd == current {
				go c.handleServerRequest(cmd, msg, turn)
			}
			return
		}
		if len(msg.ID) > 0 && msg.Method == "" {
			var id int64
			if json.Unmarshal(msg.ID, &id) == nil {
				c.pendingMu.Lock()
				ch, ok := c.pending[id]
				var lateThread string
				if ok && c.cmd == cmd {
					delete(c.pending, id)
					select {
					case ch <- msg:
					default:
					}
				} else if c.cmd == cmd && c.lateStops[id] != "" {
					lateThread = c.lateStops[id]
					delete(c.lateStops, id)
					if guard := c.stopGuards[lateThread]; guard != nil && guard.cmd == cmd {
						if msg.Error != nil {
							c.confirmStopLocked(guard) // The original start was rejected.
						} else {
							c.bindStopLocked(guard, codexTurnID(msg.Result))
						}
					}
				}
				c.pendingMu.Unlock()
				if lateThread != "" && msg.Error == nil {
					if turnID := codexTurnID(msg.Result); turnID != "" {
						go c.interrupt(cmd, lateThread, turnID)
					}
				}
			}
			return
		}
		if msg.Method != "" {
			c.routeProcessEvent(cmd, msg.Method, msg.Params)
		}

	})
	_ = cmd.Wait()
	// Unblock any waiter (including initialize inside ensureStarted holding c.mu)
	// BEFORE acquiring c.mu so an early process exit never deadlocks until timeout.
	c.pendingMu.Lock()
	// resetLocked closes RPC waiters before it even asks the OS to kill the
	// process. Only Wait (including an old reader) proves the writer is gone.
	for _, guard := range c.stopGuards {
		if guard.cmd == cmd {
			c.confirmStopLocked(guard)
		}
	}
	if c.cmd != cmd {
		c.pendingMu.Unlock()
		return
	}
	c.closeWaitersLocked()
	c.pendingMu.Unlock()
	c.mu.Lock()
	if c.cmd == cmd {
		c.resetLocked()
	}
	c.mu.Unlock()
}

func (c *codexAppServerClient) routeThreadEvent(method string, params json.RawMessage) {
	cmd, _ := c.process()
	c.routeProcessEvent(cmd, method, params)
}

func (c *codexAppServerClient) routeProcessEvent(cmd *exec.Cmd, method string, params json.RawMessage) {
	id := extractThreadID(params)
	if id == "" {
		return
	}
	c.subMu.RLock()
	defer c.subMu.RUnlock()
	if current, _ := c.process(); cmd != current {
		return
	}
	if cb := c.subs[id]; cb != nil {
		cb(method, params)
	}
	if method == "turn/completed" {
		c.pendingMu.Lock()
		if guard := c.stopGuards[id]; guard != nil && guard.cmd == cmd {
			c.recordTerminalLocked(guard, codexTurnID(params))
		}
		c.pendingMu.Unlock()
	}
}

func (c *codexAppServerClient) handleServerRequest(cmd *exec.Cmd, msg codexRPCMsg, turn *codexApprovalTurn) {
	switch msg.Method {
	case "item/commandExecution/requestApproval", "item/fileChange/requestApproval":
		decision := "decline"
		if turn != nil && turn.allow(msg) {
			decision = "accept"
		}
		_ = c.sendJSON(cmd, map[string]any{
			"jsonrpc": "2.0",
			"id":      json.RawMessage(msg.ID),
			"result":  map[string]any{"decision": decision},
		})
	default:
		_ = c.sendJSON(cmd, map[string]any{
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
		if resp.ThreadID != "" && resp.ThreadID != resp.Thread.ID {
			return ""
		}
		return resp.Thread.ID
	}
	return resp.ThreadID
}

func formatCodexResumeErr(err error) error {
	if err == nil {
		return nil
	}
	if strings.Contains(strings.ToLower(err.Error()), "already has an active writer") {
		return fmt.Errorf("该 Codex 会话正被电脑端 Codex App 占用写入锁，请先在桌面端关闭/切换该会话，或使用「主机 → 官方远控」中的 Codex 官方 Remote")
	}
	return err
}

func (c *codexAppServerClient) evictThread(threadID string) {
	if threadID == "" {
		return
	}
	c.loadedMu.Lock()
	delete(c.loaded, threadID)
	c.loadedMu.Unlock()
}

type codexThreadScope struct {
	cwd, sandbox, approval string
}

func newCodexThreadScope(cwd, mode string) codexThreadScope {
	s := codexThreadScope{cwd: cwd, sandbox: "workspace-write", approval: codexApprovalPolicy(mode)}
	if strings.EqualFold(strings.TrimSpace(mode), "readonly") {
		s.sandbox = "read-only"
	}
	return s
}

func (c *codexAppServerClient) ensureThread(
	ctx context.Context,
	cmd *exec.Cmd,
	threadID, cwd, model, permissionMode string,
	emit func(StreamEvent),
) (string, error) {
	scope := newCodexThreadScope(cwd, permissionMode)
	if threadID != "" {
		c.loadedMu.Lock()
		cached := c.loaded[threadID]
		busy := c.activeTurns[threadID] > 0
		var cachedCopy *codexLoadedThread
		if cached != nil {
			cp := *cached
			cachedCopy = &cp
		}
		c.loadedMu.Unlock()

		if cachedCopy != nil && busy && cachedCopy.scope != scope {
			return "", fmt.Errorf("Codex 会话正在使用其他目录或权限，请稍后重试")
		}
		if cachedCopy != nil && !busy && (cachedCopy.scope != scope || isCodexThreadStale(defaultCodexSessionsDir(), threadID, cachedCopy)) {
			emit(StreamEvent{Type: "status", Text: "正在刷新 Codex 会话和执行权限..."})
			unsubCtx, unsubCancel := context.WithTimeout(ctx, 3*time.Second)
			_, unsubErr := c.call(unsubCtx, cmd, "thread/unsubscribe", map[string]any{"threadId": threadID})
			unsubCancel()
			if unsubErr != nil && cachedCopy.scope != scope {
				return "", fmt.Errorf("无法切换 Codex 执行权限: %w", unsubErr)
			}
			c.loadedMu.Lock()
			delete(c.loaded, threadID)
			c.loadedMu.Unlock()
			cachedCopy = nil
		}
		if cachedCopy != nil {
			c.loadedMu.Lock()
			if cur := c.loaded[threadID]; cur != nil {
				cur.lastUsed = time.Now()
			}
			c.loadedMu.Unlock()
			return threadID, nil
		}
		emit(StreamEvent{Type: "status", Text: "正在连接原 Codex 会话..."})
		params := map[string]any{
			"threadId":       threadID,
			"cwd":            cwd,
			"excludeTurns":   true,
			"approvalPolicy": scope.approval,
			"sandbox":        scope.sandbox,
		}
		if model != "" {
			params["model"] = model
		}
		res, err := c.call(ctx, cmd, "thread/resume", params)
		if err != nil {
			return "", formatCodexResumeErr(err)
		}
		if tid := extractThreadID(res); tid != "" && tid != threadID {
			return "", fmt.Errorf("Codex 返回的线程编号与请求不一致，已停止发送")
		}
		return c.cacheThread(cmd, threadID, scope)
	}
	emit(StreamEvent{Type: "status", Text: "正在创建 Codex 会话..."})
	params := map[string]any{
		"cwd":            cwd,
		"approvalPolicy": scope.approval,
		"sandbox":        scope.sandbox,
	}
	if model != "" {
		params["model"] = model
	}
	res, err := c.call(ctx, cmd, "thread/start", params)
	if err != nil {
		return "", err
	}
	threadID = extractThreadID(res)
	if threadID == "" {
		return "", fmt.Errorf("codex thread/start returned empty threadId")
	}
	return c.cacheThread(cmd, threadID, scope)
}

func (c *codexAppServerClient) cacheThread(cmd *exec.Cmd, threadID string, scope codexThreadScope) (string, error) {
	fp, mtime, sz := probeCodexSessionDisk(defaultCodexSessionsDir(), threadID, "")
	c.loadedMu.Lock()
	defer c.loadedMu.Unlock()
	if current, _ := c.process(); current != cmd {
		return "", fmt.Errorf("codex app-server connection changed")
	}
	c.loaded[threadID] = &codexLoadedThread{
		scope:     scope,
		lastUsed:  time.Now(),
		filePath:  fp,
		diskMtime: mtime,
		diskSize:  sz,
	}
	return threadID, nil
}

func (c *codexAppServerClient) tryQueueFallback(ctx context.Context, threadID, prompt string) error {
	if c.bin == "" || threadID == "" || strings.TrimSpace(prompt) == "" {
		return fmt.Errorf("queue fallback unavailable")
	}
	qCtx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	cmd := procutil.HideWindow(exec.CommandContext(
		qCtx, c.bin, "queue", "--thread", threadID, "--message", prompt,
	))
	out, err := cmd.CombinedOutput()
	if err != nil {
		return fmt.Errorf("%w: %s", err, strings.TrimSpace(string(out)))
	}
	return nil
}

func (c *codexAppServerClient) runTurn(
	ctx context.Context,
	req TurnRequest,
	emit func(StreamEvent),
) (result TurnResult, resultErr error) {
	cwd := strings.TrimSpace(req.Workdir)
	if cwd == "" {
		cwd, _ = os.Getwd()
	}
	model := strings.TrimSpace(req.Model)
	if strings.HasPrefix(model, "MODEL_") {
		model = ""
	}
	effort := normalizeEffort(req.ReasoningEffort)

	reqThreadID := strings.TrimSpace(req.RemoteSessionID)
	// A process reset can release a held thread before our deferred cleanup.
	// Use this invocation's identity even when the next turn has the same mode.
	owner := &req
	if reqThreadID != "" {
		release, err := reserveNativeTurn(&c.nativeTurns, reqThreadID, owner)
		if err != nil {
			return TurnResult{}, err
		}
		defer release()
	}
	c.loadedMu.Lock()
	c.turnUsers++
	c.loadedMu.Unlock()
	defer func() {
		c.loadedMu.Lock()
		c.turnUsers--
		c.loadedMu.Unlock()
		c.releaseIfIdle()
	}()
	if err := ctx.Err(); err != nil {
		if reqThreadID != "" {
			cmd, _ := c.process()
			c.releaseThreadAfterTurn(cmd, reqThreadID)
		}
		return TurnResult{}, err
	}
	if err := c.ensureStarted(ctx); err != nil {
		return TurnResult{}, err
	}
	cmd, exited := c.process()
	threadID, err := c.ensureThread(ctx, cmd, reqThreadID, cwd, model, req.PermissionMode, emit)
	if err != nil {
		if reqThreadID != "" && req.PermissionMode == "full_access" && strings.Contains(err.Error(), "占用写入锁") {
			emit(StreamEvent{Type: "status", Text: "检测到桌面端占用锁，尝试通过 codex queue 排队投递..."})
			if qErr := c.tryQueueFallback(ctx, reqThreadID, req.Prompt); qErr == nil {
				msg := "已通过官方 `codex queue` 将你的指令加入该 Codex 会话队列，电脑端正在按序处理。"
				emit(StreamEvent{Type: "delta", Text: msg})
				return TurnResult{AssistantText: msg, RemoteSessionID: reqThreadID}, nil
			}
		}
		return TurnResult{}, err
	}
	if threadID != reqThreadID {
		release, err := reserveNativeTurn(&c.nativeTurns, threadID, owner)
		if err != nil {
			return TurnResult{}, err
		}
		defer release()
	}
	c.loadedMu.Lock()
	c.activeTurns[threadID]++
	c.loadedMu.Unlock()
	guard := &codexStopGuard{cmd: cmd, thread: threadID, done: make(chan struct{})}
	defer c.detachGuard(guard)

	var (
		turnMu    sync.Mutex
		fullText  strings.Builder
		deltaSeen = make(map[string]bool)
		lastItem  string
		turnErr   error
	)
	doneCh := make(chan struct{})

	events := codexTurnEvents{deliver: func(method string, params json.RawMessage) {
		// A stop can race the final answer. Finish assembling a result for
		// the server's authority check, without streaming any new content.
		if ctx.Err() != nil && method != "turn/completed" && method != "item/agentMessage/delta" && method != "item/completed" {
			return
		}
		switch method {
		case "item/agentMessage/delta":
			var d struct {
				ItemID string `json:"itemId"`
				Delta  string `json:"delta"`
			}
			if json.Unmarshal(params, &d) == nil && d.Delta != "" {
				turnMu.Lock()
				key := d.ItemID
				if key == "" {
					key = "_default"
				}
				sep := ""
				if lastItem != "" && lastItem != key && fullText.Len() > 0 && !strings.HasSuffix(fullText.String(), "\n") {
					sep = "\n\n"
				}
				lastItem = key
				deltaSeen[key] = true
				fullText.WriteString(sep + d.Delta)
				turnMu.Unlock()
				if ctx.Err() == nil {
					emit(StreamEvent{Type: "delta", Text: sep + d.Delta})
				}
			}
		case "item/reasoning/summaryTextDelta", "item/reasoning/textDelta":
			var rd struct {
				Delta string `json:"delta"`
			}
			if json.Unmarshal(params, &rd) == nil && rd.Delta != "" {
				emit(StreamEvent{Type: "thought", Text: rd.Delta})
			} else {
				emit(StreamEvent{Type: "status", Text: "Codex 正在深度推理..."})
			}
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
			var it struct {
				Item map[string]any `json:"item"`
			}
			if json.Unmarshal(params, &it) == nil && it.Item != nil {
				typ, _ := it.Item["type"].(string)
				if typ == "agentMessage" {
					itemID, _ := it.Item["id"].(string)
					if itemID == "" {
						itemID = "_default"
					}
					if txt, _ := it.Item["text"].(string); txt != "" {
						turnMu.Lock()
						already := deltaSeen[itemID] || deltaSeen["_default"]
						var outChunk string
						if !already {
							sep := ""
							if fullText.Len() > 0 && !strings.HasSuffix(fullText.String(), "\n") {
								sep = "\n\n"
							}
							outChunk = sep + txt
							fullText.WriteString(outChunk)
							lastItem = itemID
							deltaSeen[itemID] = true
						}
						turnMu.Unlock()
						if outChunk != "" && ctx.Err() == nil {
							emit(StreamEvent{Type: "delta", Text: outChunk})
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
				turnMu.Lock()
				if tc.Turn.Status == "interrupted" {
					turnErr = ErrCodexInterrupted
				} else if tc.Turn.Error != nil && tc.Turn.Error.Message != "" {
					turnErr = errors.New(tc.Turn.Error.Message)
				} else if tc.Turn.Status == "failed" {
					turnErr = errors.New("Codex 回合执行失败")
				}
				turnMu.Unlock()
			}
			close(doneCh)
		case "error":
			var er struct {
				Message string `json:"message"`
			}
			if json.Unmarshal(params, &er) == nil && er.Message != "" {
				turnMu.Lock()
				turnErr = errors.New(er.Message)
				turnMu.Unlock()
			}
		}
	}}
	terminalResult := func() (TurnResult, error) {
		turnMu.Lock()
		defer turnMu.Unlock()
		err := turnErr
		if ctx.Err() != nil && errors.Is(err, ErrCodexInterrupted) {
			err = fmt.Errorf("%w: %w", err, ctx.Err())
		}
		return TurnResult{AssistantText: strings.TrimSpace(fullText.String()), RemoteSessionID: threadID}, err
	}
	c.subMu.Lock()
	c.subs[threadID] = events.receive
	c.subMu.Unlock()
	defer func() {
		// Keep the subscription until unsubscribe finishes. A late start
		// response can now identify a buffered completion before we return.
		c.releaseThreadAfterTurn(cmd, threadID)
		c.subMu.Lock()
		delete(c.subs, threadID)
		c.subMu.Unlock()
		if errors.Is(resultErr, ErrCodexStopUnconfirmed) {
			c.pendingMu.Lock()
			id := guard.turn
			c.pendingMu.Unlock()
			if id != "" && events.id == "" {
				_ = events.bind(id)
			}
			select {
			case <-doneCh:
				result, resultErr = terminalResult()
			default:
			}
		}
	}()

	// A session callback can revoke a binding or cancel the turn. Install
	// ownership and cleanup before exposing the native ID to the caller.
	if reqThreadID == "" {
		emit(StreamEvent{Type: "session", RemoteSessionID: threadID})
	}
	if err := ctx.Err(); err != nil {
		return TurnResult{}, err
	}

	approvalCtx, endApprovals := context.WithCancel(ctx)
	turn := &codexApprovalTurn{ctx: approvalCtx, mode: req.PermissionMode, approve: req.Approve, thread: threadID, ready: make(chan struct{})}
	c.approvals.Store(threadID, turn)
	defer func() { endApprovals(); c.approvals.CompareAndDelete(threadID, turn) }()
	turnParams := map[string]any{
		"threadId":       threadID,
		"approvalPolicy": codexApprovalPolicy(req.PermissionMode),
		"cwd":            cwd,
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

	// A different thread can keep the shared process alive. An unconfirmed
	// stop must not free this thread for a new request in that process.
	c.pendingMu.Lock()
	if cmd != c.cmd || c.pendingClosed {
		c.pendingMu.Unlock()
		return TurnResult{RemoteSessionID: threadID}, errors.New("codex app-server connection closed")
	}
	if c.stopGuards == nil {
		c.stopGuards = make(map[string]*codexStopGuard)
	}
	c.stopGuards[threadID] = guard
	c.pendingMu.Unlock()
	unconfirmed := func(cause error) (TurnResult, error) {
		c.pendingMu.Lock()
		guard.held = true
		c.nativeTurns.CompareAndSwap(threadID, owner, guard)
		c.pendingMu.Unlock()
		turnMu.Lock()
		out := strings.TrimSpace(fullText.String())
		turnMu.Unlock()
		if !errors.Is(cause, ErrCodexStopUnconfirmed) {
			cause = fmt.Errorf("%w: %w", ErrCodexStopUnconfirmed, cause)
		}
		return TurnResult{AssistantText: out, RemoteSessionID: threadID, StopDone: guard.done}, cause
	}
	emit(StreamEvent{Type: "status", Text: "Codex 正在思考..."})
	turnRes, err := c.call(ctx, cmd, "turn/start", turnParams)
	if err != nil && ctx.Err() == nil {
		lower := strings.ToLower(err.Error())
		if strings.Contains(lower, "not found") || strings.Contains(lower, "not loaded") {
			c.loadedMu.Lock()
			delete(c.loaded, threadID)
			c.loadedMu.Unlock()
			if _, rerr := c.ensureThread(ctx, cmd, threadID, cwd, model, req.PermissionMode, emit); rerr == nil {
				turnRes, err = c.call(ctx, cmd, "turn/start", turnParams)
			}
		}
	}
	if err != nil {
		if errors.Is(err, ErrCodexStopUnconfirmed) {
			return unconfirmed(err)
		}
		return TurnResult{RemoteSessionID: threadID}, err
	}
	turnID := codexTurnID(turnRes)
	if turnID == "" {
		return unconfirmed(errors.New("codex turn/start returned no unambiguous turn ID"))
	}
	c.pendingMu.Lock()
	c.bindStopLocked(guard, turnID)
	c.pendingMu.Unlock()
	if err := events.bind(turnID); err != nil {
		c.interrupt(cmd, threadID, turnID)
		return unconfirmed(err)
	}
	turn.id = turnID
	close(turn.ready)

	select {
	case <-doneCh:
	case <-exited:
		select {
		case <-doneCh: // The reader processed a matching completion before EOF.
		default:
			if ctx.Err() != nil {
				return unconfirmed(ctx.Err())
			}
			return TurnResult{RemoteSessionID: threadID}, fmt.Errorf("codex app-server 进程意外退出，请重试")
		}
	case <-ctx.Done():
		select {
		case <-doneCh:
		default:
			// The successful write of an interrupt does not mean the turn
			// has finished. Only its matching turn/completed releases it.
			if err := c.interrupt(cmd, threadID, turnID); err == nil {
				select {
				case <-doneCh:
				case <-exited:
				case <-time.After(codexStopGrace):
				}
			}
			// The reader may have processed the terminal event just before
			// EOF, or while the interrupt was being written.
			select {
			case <-doneCh:
			default:
				return unconfirmed(ctx.Err())
			}
		}
	}

	return terminalResult()
}

func (c *codexAppServerClient) interrupt(cmd *exec.Cmd, threadID, turnID string) error {
	return c.sendJSON(cmd, map[string]any{
		"jsonrpc": "2.0",
		"id":      c.nextID.Add(1),
		"method":  "turn/interrupt",
		"params":  map[string]any{"threadId": threadID, "turnId": turnID},
	})
}
