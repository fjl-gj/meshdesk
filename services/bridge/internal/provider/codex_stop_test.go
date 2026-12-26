package provider

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"testing"
	"time"
)

// Keep a different turn active so cancelling this one cannot simply shut
// down the shared app-server. Use its real reader and pending RPC table.
func TestNativeCodexStop(t *testing.T) {
	for _, scenario := range []string{"ack-first", "cancel-first", "ack-during-unsubscribe", "no-ack", "no-terminal"} {
		t.Run(scenario, func(t *testing.T) {
			c, req := newCodexTurnFixture(t)
			out := make(approvalSink, 16)
			c.stdin = out
			c.exited = make(chan struct{})
			cmd := c.cmd
			r, w := io.Pipe()
			done := make(chan struct{})
			go func() { defer close(done); c.readLoop(cmd, r) }()
			t.Cleanup(func() { w.Close(); <-done })
			ctx, cancel := context.WithCancel(t.Context())
			defer cancel()
			result := make(chan error, 1)
			var partial string
			var stopDone <-chan struct{}
			go func() {
				res, err := c.runTurn(ctx, req, func(StreamEvent) {})
				partial = res.AssistantText
				stopDone = res.StopDone
				result <- err
			}()
			next := func(method string) codexRPCMsg {
				t.Helper()
				var q codexRPCMsg
				select {
				case s := <-out:
					if err := json.Unmarshal([]byte(s), &q); err != nil {
						t.Fatal(err)
					}
					if q.Method != method || extractThreadID(q.Params) != "x" {
						t.Fatalf("wanted %s on x, got %s", method, s)
					}
				case <-time.After(codexStopGrace + 3*time.Second):
					t.Fatalf("missing %s", method)
				}
				return q
			}
			send := func(line string) {
				t.Helper()
				if _, err := fmt.Fprintln(w, line); err != nil {
					t.Fatal(err)
				}
			}
			first := next("turn/start")
			ack := fmt.Sprintf(`{"id":%s,"result":{"turn":{"id":"one"}}}`, first.ID)
			if scenario == "ack-first" {
				item, _ := c.approvals.Load("x")
				send(ack)
				select {
				case <-item.(*codexApprovalTurn).ready:
				case <-time.After(2 * time.Second):
					t.Fatal("turn not bound")
				}
				c.routeThreadEvent("item/agentMessage/delta", json.RawMessage(`{"threadId":"x","turnId":"one","delta":"partial"}`))
			}
			cancel()
			if scenario != "no-ack" && scenario != "ack-during-unsubscribe" {
				if scenario != "ack-first" {
					send(`{"method":"turn/completed","params":{"threadId":"x","turn":{"id":"previous","status":"completed"}}}`)
					send(ack)
				}
				q := next("turn/interrupt")
				if codexTurnID(q.Params) != "one" {
					t.Fatalf("wrong stop target %s", q.Params)
				}
				send(fmt.Sprintf(`{"id":%s,"result":{}}`, q.ID))
				send(`{"method":"turn/completed","params":{"threadId":"other","turn":{"id":"one","status":"interrupted"}}}`)
				if scenario != "no-terminal" {
					send(`{"method":"turn/completed","params":{"threadId":"x","turn":{"id":"one","status":"interrupted"}}}`)
				}
			}
			q := next("thread/unsubscribe")
			if _, owned := c.nativeTurns.Load("x"); !owned {
				t.Fatal("ownership lost during unsubscribe")
			}
			if scenario == "ack-during-unsubscribe" {
				// Original reproduction: the start reply arrives only after
				// we have already started to unsubscribe. Do not lose it.
				send(ack)
				if got := next("turn/interrupt"); codexTurnID(got.Params) != "one" {
					t.Fatalf("wrong late stop target %s", got.Params)
				}
				send(ack) // A duplicate must not trigger another stop.
			}
			send(fmt.Sprintf(`{"id":%s,"result":{"status":"unsubscribed"}}`, q.ID))
			err := <-result
			unknown := scenario != "ack-first" && scenario != "cancel-first"
			if !errors.Is(err, context.Canceled) || errors.Is(err, ErrCodexStopUnconfirmed) != unknown {
				t.Fatalf("unexpected stop result %v", err)
			}
			if errors.Is(err, ErrCodexInterrupted) == unknown || (scenario == "ack-first" && partial != "partial") {
				t.Fatalf("lost native interruption or partial response: %v, %q", err, partial)
			}
			if _, busy := c.nativeTurns.Load("x"); busy != unknown || c.cmd != cmd || c.activeTurns["other"] != 1 || len(out) != 0 {
				t.Fatal("incorrect thread scope or ownership after stop")
			}
			if unknown {
				if _, err := c.runTurn(t.Context(), req, func(StreamEvent) {}); err == nil || len(out) != 0 {
					t.Fatal("new request entered a thread with an unconfirmed turn")
				}
				if stopDone == nil {
					t.Fatal("unconfirmed writer has no release signal")
				}
				c.routeThreadEvent("turn/completed", json.RawMessage(`{"threadId":"x","turn":{"id":"old","status":"interrupted"}}`))
				c.routeThreadEvent("turn/completed", json.RawMessage(`{"threadId":"other","turn":{"id":"one","status":"interrupted"}}`))
				select {
				case <-stopDone:
					t.Fatal("unrelated completion released unconfirmed writer")
				default:
				}
				if scenario != "no-ack" {
					c.routeThreadEvent("turn/completed", json.RawMessage(`{"threadId":"x","turn":{"id":"one","status":"interrupted"}}`))
					select {
					case <-stopDone:
					default:
						t.Fatal("matched completion did not release the workspace")
					}
					if _, busy := c.nativeTurns.Load("x"); busy {
						t.Fatal("late completion left the original thread blocked")
					}
				}
			}
			cmd.Process = nil
			w.Close()
			<-done
			if unknown {
				select {
				case <-stopDone:
				default:
					t.Fatal("process exit did not release workspace")
				}
			}
			if _, busy := c.nativeTurns.Load("x"); busy || len(c.lateStops) != 0 || len(c.stopGuards) != 0 {
				t.Fatal("exited generation still owns thread")
			}
		})
	}
}

func TestNativeCodexStopOldCleanupCannotReleaseNextTurn(t *testing.T) {
	// An unconfirmed turn hands its reservation to the process. A reset can
	// free it before the old runTurn's deferred CompareAndDelete executes.
	var previous any
	for generation := 0; generation < 2; generation++ {
		c, req := newCodexTurnFixture(t)
		c.stdin = codexDelayedRPC{client: c, early: func() {
			owner, ok := c.nativeTurns.Load(req.RemoteSessionID)
			if !ok {
				t.Fatal("turn started without a reservation")
			}
			if previous != nil && c.nativeTurns.CompareAndDelete(req.RemoteSessionID, previous) {
				t.Error("late cleanup released a new turn with the same permission mode")
			}
			previous = owner
		}, late: func() {
			c.routeThreadEvent("turn/completed", json.RawMessage(`{"threadId":"x","turn":{"id":"new","status":"completed"}}`))
		}}
		ctx, cancel := context.WithTimeout(t.Context(), 3*time.Second)
		_, err := c.runTurn(ctx, req, func(StreamEvent) {})
		cancel()
		if err != nil {
			t.Fatal(err)
		}
	}
}

func TestNativeCodexInterrupted(t *testing.T) {
	for _, status := range []string{"failed", "completed", "interrupted"} {
		t.Run(status, func(t *testing.T) {
			c, req := newCodexTurnFixture(t)
			c.stdin = codexDelayedRPC{client: c, late: func() {
				c.routeThreadEvent("item/agentMessage/delta", json.RawMessage(`{"threadId":"x","turnId":"new","delta":"partial"}`))
				c.routeThreadEvent("turn/completed", json.RawMessage(fmt.Sprintf(`{"threadId":"x","turn":{"id":"new","status":%q,"error":null}}`, status)))
			}}
			ctx, cancel := context.WithTimeout(t.Context(), 3*time.Second)
			defer cancel()
			res, err := c.runTurn(ctx, req, func(StreamEvent) {})
			if res.AssistantText != "partial" || (err == nil) != (status == "completed") ||
				errors.Is(err, ErrCodexInterrupted) != (status == "interrupted") {
				t.Fatalf("status=%s, answer=%q err=%v", status, res.AssistantText, err)
			}
		})
	}
}
