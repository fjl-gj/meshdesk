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

// No Codex process. Use the normal RPC reader and a synthetic second active turn.
func TestNativeCodexLateStartTerminal(t *testing.T) {
	for _, trial := range []string{"early-terminal-fast-ack", "early-terminal-late-ack", "late-ack-terminal", "unrelated-terminal-late-ack", "ack-after-detach"} {
		t.Run(trial, func(t *testing.T) {
			c, req := newCodexTurnFixture(t)
			req.PermissionMode = "full_access"
			c.loaded["x"].scope = newCodexThreadScope(req.Workdir, req.PermissionMode)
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
			type pair struct {
				res TurnResult
				err error
			}
			result := make(chan pair, 1)
			go func() { res, err := c.runTurn(ctx, req, func(StreamEvent) {}); result <- pair{res, err} }()
			read := func(expected string) codexRPCMsg {
				t.Helper()
				select {
				case line := <-out:
					var q codexRPCMsg
					if json.Unmarshal([]byte(line), &q) != nil || q.Method != expected || extractThreadID(q.Params) != "x" {
						t.Fatal("unexpected request", expected, line)
					}
					return q
				case <-time.After(4 * time.Second):
					t.Fatal("no request", expected)
				}
				return codexRPCMsg{}
			}
			start := read("turn/start")
			terminal := func(turn string) {
				fmt.Fprintf(w, "{\"method\":\"item/agentMessage/delta\",\"params\":{\"threadId\":\"x\",\"turnId\":%q,\"delta\":%q}}\n", turn, "answer-"+turn)
				fmt.Fprintf(w, "{\"method\":\"turn/completed\",\"params\":{\"threadId\":\"x\",\"turn\":{\"id\":%q,\"status\":\"completed\"}}}\n", turn)
			}
			reply := func() { fmt.Fprintf(w, "{\"id\":%s,\"result\":{\"turn\":{\"id\":\"one\"}}}\n", start.ID) }
			cancel()
			if trial == "unrelated-terminal-late-ack" {
				terminal("old")
			} else if trial != "late-ack-terminal" {
				terminal("one")
			}
			if trial == "early-terminal-fast-ack" {
				reply()
			}
			unsub := read("thread/unsubscribe")
			if trial != "early-terminal-fast-ack" && trial != "ack-after-detach" {
				reply()
				if q := read("turn/interrupt"); codexTurnID(q.Params) != "one" {
					t.Fatal("wrong interrupt")
				}
				if trial == "late-ack-terminal" {
					terminal("one")
				}
			}
			fmt.Fprintf(w, "{\"id\":%s,\"result\":{\"status\":\"unsubscribed\"}}\n", unsub.ID)
			got := <-result
			unknown := trial == "unrelated-terminal-late-ack" || trial == "ack-after-detach"
			if unknown {
				if !errors.Is(got.err, ErrCodexStopUnconfirmed) || got.res.AssistantText != "" {
					t.Fatalf("unconfirmed completion produced a reply: %+v %v", got.res, got.err)
				}
			} else if got.err != nil || got.res.AssistantText != "answer-one" {
				t.Fatalf("lost a confirmed reply: %+v %v", got.res, got.err)
			}
			if trial == "ack-after-detach" {
				select {
				case <-got.res.StopDone:
					t.Fatal("released on a terminal without its RPC ID")
				default:
				}
				reply()
				if q := read("turn/interrupt"); codexTurnID(q.Params) != "one" {
					t.Fatal("wrong late interrupt")
				}
			}
			held := false
			if got.res.StopDone != nil {
				select {
				case <-got.res.StopDone:
				default:
					held = true
				}
			}
			_, busy := c.nativeTurns.Load("x")
			t.Logf("mode=%s uncertain=%v writerSignalPending=%v nativeBusy=%v otherActive=%d", req.PermissionMode, errors.Is(got.err, ErrCodexStopUnconfirmed), held, busy, c.activeTurns["other"])
			if c.activeTurns["other"] != 1 || c.cmd != cmd {
				t.Fatal("shared-process fixture did not stay alive")
			}
			if trial == "unrelated-terminal-late-ack" {
				if !held || !busy {
					t.Error("unrelated terminal unblocked the writer")
				}
			} else if held || busy {
				t.Error("start RPC ID and matching terminal both received but writer remains held until process exit")
			}
			cmd.Process = nil
			w.Close()
			<-done
			if got.res.StopDone != nil {
				select {
				case <-got.res.StopDone:
				default:
					t.Error("writer not released at reader exit")
				}
			}
		})
	}
}
