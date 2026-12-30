package server

import (
	"context"
	"errors"
	"fmt"
	"testing"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
)

type codexAfterResult struct {
	codexOutcomeAgent
	done chan struct{}
}

func (p *codexAfterResult) RunTurn(ctx context.Context, req provider.TurnRequest, emit func(provider.StreamEvent)) (provider.TurnResult, error) {
	emit(provider.StreamEvent{Type: "delta", Text: "finished answer"})
	res := provider.TurnResult{AssistantText: "finished answer"}
	close(p.started) // Native terminal received, provider still in deferred unsubscribe.
	<-p.done
	return res, p.result
}
func TestNativeCodexStopDuringUnsubscribe(t *testing.T) {
	for _, stop := range []bool{false, true} {
		for _, status := range []string{"completed", "failed", "interrupted"} {
			t.Run(fmt.Sprintf("stop=%v/%s", stop, status), func(t *testing.T) {
				s, _, a, _, _ := newPolicyFixture(t)
				p := &codexAfterResult{codexOutcomeAgent: codexOutcomeAgent{started: make(chan struct{})}, done: make(chan struct{})}
				expected := "succeeded"
				if status == "failed" {
					p.result = errors.New("provider failure")
					expected = "failed"
				}
				if status == "interrupted" {
					p.result = provider.ErrCodexInterrupted
					expected = "cancelled"
				}
				s.registry = provider.NewRegistry(p)
				id := s.store.Create("codex", "late stop", a, "").ID
				d, _ := s.loadAnySession(id)
				r, _, _ := s.dispatchChatTurn(id, d, p, a, "query", "", "", "mobile", nil, nil, "owner")
				if r == nil {
					t.Fatal("fixture")
				}
				defer r.cancel()
				select {
				case <-p.started:
				case <-time.After(3 * time.Second):
					t.Fatal("not started")
				}
				if stop {
					if _, ok := s.cancelTask(taskActor{device: "owner"}, d, r.runID); !ok {
						t.Fatal("owner stop rejected")
					}
				}
				close(p.done)
				waitRunEnd(t, s, id)
				saved, _ := s.store.Get(id)
				t.Logf("stop=%v terminal=%s bridge=%s storedMessages=%d", stop, status, r.outcome, len(saved.Messages))
				if r.outcome != expected || (status == "completed" && len(saved.Messages) != 2) {
					t.Error("terminal replaced")
				}
			})
		}
	}
}

func TestNativeCodexStopRevocationWinsDuringCleanup(t *testing.T) {
	for _, reason := range []string{"device", "project", "binding"} {
		t.Run(reason, func(t *testing.T) {
			s, _, a, _, _ := newPolicyFixture(t)
			p := &codexAfterResult{codexOutcomeAgent: codexOutcomeAgent{started: make(chan struct{})}, done: make(chan struct{})}
			s.registry = provider.NewRegistry(p)
			id := s.store.Create("codex", "revoke", a, "").ID
			d, _ := s.loadAnySession(id)
			ctx, cancel := context.WithCancel(t.Context())
			defer cancel()
			r, _, _ := s.dispatchChatTurn(id, d, p, a, "query", "", "", "mobile", ctx, nil, "owner")
			if r == nil {
				t.Fatal("fixture")
			}
			defer r.cancel()
			select {
			case <-p.started:
			case <-time.After(3 * time.Second):
				t.Fatal("provider not started")
			}
			if _, ok := s.cancelTask(taskActor{device: "owner"}, d, r.runID); !ok {
				t.Fatal("stop failed")
			}
			switch reason {
			case "device":
				s.revokeDeviceTasks("owner")
			case "binding":
				cancel()
			case "project":
				if err := s.setAccess(a, "hidden"); err != nil {
					t.Fatal(err)
				}
				if err := s.setAccess(a, "control"); err != nil {
					t.Fatal(err)
				}
			}
			close(p.done)
			waitRunEnd(t, s, id)
			rec, _ := s.store.Get(id)
			if r.outcome != "cancelled" || r.answer != "" || len(rec.Messages) != 2 {
				t.Fatal("stale credentials used to publish a finished result", r.outcome, len(rec.Messages))
			}
			notice := rec.Messages[1]
			if notice.Content != grantChangedNotice || notice.RunID != r.runID || notice.Outcome != "cancelled" ||
				notice.Role != "assistant" || notice.Thought != "" || len(notice.ToolSteps) != 0 {
				t.Fatal("only a fixed revocation notice is allowed after losing access")
			}
		})
	}
}
