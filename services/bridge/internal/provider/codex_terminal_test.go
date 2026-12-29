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

func TestNativeCodexStopPreservesTerminalOutcome(t *testing.T) {
	for _, stop := range []bool{false, true} {
		for _, status := range []string{"completed", "failed", "interrupted"} {
			t.Run(fmt.Sprintf("stop=%v/%s", stop, status), func(t *testing.T) {
				c, req := newCodexTurnFixture(t)
				out := make(approvalSink, 16)
				c.stdin = out
				c.exited = make(chan struct{})
				cmd := c.cmd
				r, w := io.Pipe()
				done := make(chan struct{})
				go func() { defer close(done); c.readLoop(cmd, r) }()
				defer func() { cmd.Process = nil; w.Close(); <-done }()
				ctx, cancel := context.WithCancel(t.Context())
				defer cancel()
				result := make(chan error, 1)
				var answer string
				go func() {
					res, err := c.runTurn(ctx, req, func(StreamEvent) {})
					answer = res.AssistantText
					result <- err
				}()
				next := func(method string) codexRPCMsg {
					t.Helper()
					var q codexRPCMsg
					select {
					case s := <-out:
						if err := json.Unmarshal([]byte(s), &q); err != nil || q.Method != method || extractThreadID(q.Params) != "x" {
							t.Fatalf("expected %s got %s", method, s)
						}
					case <-time.After(3 * time.Second):
						t.Fatal("timeout", method)
					}
					return q
				}
				q := next("turn/start")
				item, _ := c.approvals.Load("x")
				fmt.Fprintf(w, "{\"id\":%s,\"result\":{\"turn\":{\"id\":\"one\"}}}\n", q.ID)
				select {
				case <-item.(*codexApprovalTurn).ready:
				case <-time.After(2 * time.Second):
					t.Fatal("missing start")
				}
				c.routeThreadEvent("item/agentMessage/delta", json.RawMessage(`{"threadId":"x","turnId":"one","delta":"result before stop"}`))
				if stop {
					cancel()
					q = next("turn/interrupt")
					if codexTurnID(q.Params) != "one" {
						t.Fatal("uncorrelated stop")
					}
					fmt.Fprintf(w, "{\"id\":%s,\"result\":{}}\n", q.ID)
					if status == "completed" {
						c.routeThreadEvent("item/agentMessage/delta", json.RawMessage(`{"threadId":"x","turnId":"one","delta":" + final"}`))
					}
				}
				fmt.Fprintf(w, `{"method":"turn/completed","params":{"threadId":"x","turn":{"id":"one","status":%q,"error":null}}}`+"\n", status)
				q = next("thread/unsubscribe")
				fmt.Fprintf(w, "{\"id\":%s,\"result\":{}}\n", q.ID)
				err := <-result
				t.Logf("stopRequested=%v actual=%s partial=%q providerError=%v", stop, status, answer, err)
				if status == "interrupted" && !errors.Is(err, ErrCodexInterrupted) {
					t.Error("interrupted not seen")
				}
				if status == "completed" && err != nil {
					t.Error("terminal completed lost")
				}
				if stop && status == "completed" && answer != "result before stop + final" {
					t.Error("a confirmed answer lost its final content")
				}
				if status == "failed" && (err == nil || errors.Is(err, context.Canceled)) {
					t.Error("terminal failure lost")
				}
			})
		}
	}
}
