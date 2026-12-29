package provider

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"os/exec"
	"strings"
	"testing"
	"time"
)

func TestNativeCodexOldReader(t *testing.T) {
	old, current := &exec.Cmd{}, &exec.Cmd{}
	seen := false
	queue := make(chan codexRPCMsg, 1)
	sink := make(approvalSink, 1)
	c := &codexAppServerClient{
		cmd: current, stdin: sink, exited: make(chan struct{}),
		pending: map[int64]chan codexRPCMsg{91: queue},
		subs:    map[string]func(string, json.RawMessage){"new": func(string, json.RawMessage) { seen = true }},
	}
	c.readLoop(old, strings.NewReader(`{"id":91,"result":{"old":true}}
{"method":"turn/completed","params":{"threadId":"new","turn":{"id":"previous"}}}
`))
	if c.pendingClosed || len(c.pending) == 0 || len(queue) != 0 || seen {
		t.Errorf("old reader modified new client: pendingClosed=%v remaining=%d subscriber invoked=%v", c.pendingClosed, len(c.pending), seen)
	}
	c.interrupt(old, "new", "previous")
	c.handleServerRequest(old, codexRPCMsg{Method: "item/fileChange/requestApproval", ID: json.RawMessage("1")}, nil)
	if len(sink) != 0 {
		t.Fatal("old interrupt or approval reached replacement process")
	}
	select {
	case <-c.exited:
		t.Fatal("replacement process exit signalled")
	default:
	}
}

func TestNativeCodexEOFUnblocksInitialize(t *testing.T) {
	cmd := &exec.Cmd{}
	queue := make(chan codexRPCMsg, 1)
	c := &codexAppServerClient{cmd: cmd, exited: make(chan struct{}), pending: map[int64]chan codexRPCMsg{1: queue}}
	c.mu.Lock() // initialize holds the lifecycle lock until the reader wakes its waiter.
	done := make(chan struct{})
	go func() { defer close(done); c.readLoop(cmd, strings.NewReader("")) }()
	select {
	case _, ok := <-queue:
		c.mu.Unlock()
		if ok {
			t.Fatal("unexpected reply")
		}
	case <-time.After(3 * time.Second):
		c.mu.Unlock()
		t.Fatal("reader blocked on initialize")
	}
	select {
	case <-done:
	case <-time.After(3 * time.Second):
		t.Fatal("reader failed to terminate")
	}
	if c.cmd != nil || !c.pendingClosed || len(c.pending) != 0 {
		t.Fatal("current EOF left stale state")
	}
	select {
	case <-c.exited:
	default:
		t.Fatal("turn did not receive process exit")
	}
}

type codexDelayedRPC struct {
	client      *codexAppServerClient
	early, late func()
}

func (w codexDelayedRPC) Close() error { return nil }
func (w codexDelayedRPC) Write(b []byte) (int, error) {
	var call struct {
		ID     int64
		Method string
	}
	if err := json.Unmarshal(b, &call); err != nil {
		panic(err)
	}
	c := w.client
	c.pendingMu.Lock()
	reply := c.pending[call.ID]
	c.pendingMu.Unlock()
	if reply == nil {
		return len(b), nil
	}
	if call.Method == "turn/start" && w.early != nil {
		w.early()
	}
	reply <- codexRPCMsg{Result: json.RawMessage(`{"turn":{"id":"new"}}`)}
	if call.Method == "turn/start" && w.late != nil {
		registered, _ := c.approvals.Load("x")
		next := registered.(*codexApprovalTurn)
		go func() {
			select {
			case <-next.ctx.Done():
				return
			case <-next.ready:
			}
			if next.id != "new" {
				return
			}
			w.late()
		}()
	}
	return len(b), nil
}

func newCodexTurnFixture(t *testing.T) (*codexAppServerClient, TurnRequest) {
	t.Helper()
	dir := t.TempDir()
	c := &codexAppServerClient{
		cmd:         &exec.Cmd{Process: &os.Process{}},
		pending:     map[int64]chan codexRPCMsg{},
		subs:        map[string]func(string, json.RawMessage){},
		activeTurns: map[string]int{"other": 1},
		loaded:      map[string]*codexLoadedThread{"x": {scope: newCodexThreadScope(dir, "readonly"), lastUsed: time.Now()}},
	}
	return c, TurnRequest{RemoteSessionID: "x", Workdir: dir, Prompt: "new", PermissionMode: "readonly"}
}

func TestNativeCodexDelayedTurn(t *testing.T) {
	c, req := newCodexTurnFixture(t)
	ctx, cancel := context.WithTimeout(t.Context(), 3*time.Second)
	defer cancel()
	c.stdin = codexDelayedRPC{client: c, late: func() {
		c.routeThreadEvent("item/agentMessage/delta", json.RawMessage(`{"threadId":"x","turnId":"old","itemId":"old-text","delta":"stale reply"}`))
		c.routeThreadEvent("turn/completed", json.RawMessage(`{"threadId":"x","turn":{"id":"old","status":"completed"}}`))
		cancel()
	}}
	res, err := c.runTurn(ctx, req, func(StreamEvent) {})
	if !errors.Is(err, context.Canceled) || res.AssistantText != "" {
		t.Errorf("new turn falsely completed on previous turn's events: response=%q err=%v", res.AssistantText, err)
	}
}

func TestNativeCodexTurnEventOrder(t *testing.T) {
	c, req := newCodexTurnFixture(t)
	noise := func() {
		for _, method := range []string{"item/started", "item/agentMessage/delta", "item/reasoning/textDelta", "item/completed", "error", "turn/completed"} {
			c.routeThreadEvent(method, json.RawMessage(`{"threadId":"x","turnId":"old","turn":{"id":"old"},"item":{"type":"commandExecution","command":"old"},"delta":"old","message":"old"}`))
		}
		c.routeThreadEvent("turn/completed", json.RawMessage(`{"threadId":"x","turnId":"new","turn":{"id":"old"}}`))
		c.routeThreadEvent("turn/completed", json.RawMessage(`{"threadId":"x"}`))
	}
	c.stdin = codexDelayedRPC{client: c, early: func() {
		noise()
		c.routeThreadEvent("item/agentMessage/delta", json.RawMessage(`{"threadId":"x","turnId":"new","delta":"early"}`))
	}, late: func() {
		noise()
		c.routeThreadEvent("item/started", json.RawMessage(`{"threadId":"x","turnId":"new","item":{"type":"commandExecution","command":"test"}}`))
		c.routeThreadEvent("item/agentMessage/delta", json.RawMessage(`{"threadId":"x","turnId":"new","delta":"late"}`))
		c.routeThreadEvent("turn/completed", json.RawMessage(`{"threadId":"x","turn":{"id":"new","status":"completed"}}`))
	}}
	ctx, cancel := context.WithTimeout(t.Context(), 3*time.Second)
	defer cancel()
	var events []string
	res, err := c.runTurn(ctx, req, func(evt StreamEvent) {
		if evt.Type != "status" {
			events = append(events, evt.Type+"="+evt.Text)
		}
	})
	if err != nil || res.AssistantText != "earlylate" || strings.Join(events, ",") != "delta=early,tool=test,delta=late" {
		t.Fatalf("event order or ownership lost: %v, %q, %v", events, res.AssistantText, err)
	}
}

func TestNativeCodexEarlyCompletionAndBufferLimit(t *testing.T) {
	var received []string
	events := codexTurnEvents{deliver: func(method string, _ json.RawMessage) {
		received = append(received, method)
	}}
	for _, method := range []string{"item/started", "turn/completed", "error"} {
		events.receive(method, json.RawMessage(`{"turnId":"current"}`))
	}
	if len(received) != 0 {
		t.Fatal("notifications escaped before turn/start returned")
	}
	if err := events.bind("current"); err != nil {
		t.Fatal(err)
	}
	events.receive("turn/completed", json.RawMessage(`{"turn":{"id":"current"}}`))
	if strings.Join(received, ",") != "item/started,turn/completed" {
		t.Fatalf("completion must be terminal and unique: %v", received)
	}
	events = codexTurnEvents{pendingBytes: maxCodexEarlyEventBytes}
	events.receive("turn/completed", json.RawMessage(`{"turnId":"current"}`))
	if err := events.bind("current"); err == nil || len(events.pending) > 0 {
		t.Fatal("overflowed buffer was accepted")
	}
}
