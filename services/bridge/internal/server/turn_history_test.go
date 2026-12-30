package server

import (
	"context"
	"errors"
	"strings"
	"testing"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
)

type historyProvider struct {
	orderedAgent
	mode string
}

func (p *historyProvider) RunTurn(ctx context.Context, _ provider.TurnRequest, emit func(provider.StreamEvent)) (provider.TurnResult, error) {
	if p.mode != "empty" {
		emit(provider.StreamEvent{Type: "delta", Text: "part "})
		emit(provider.StreamEvent{Type: "tool", ToolName: "Read", Text: "local-workspace"})
		emit(provider.StreamEvent{Type: "delta", Text: "two"})
	}
	close(p.started)
	switch p.mode {
	case "stop", "revoked":
		<-ctx.Done()
		return provider.TurnResult{}, ctx.Err()
	case "late":
		<-ctx.Done()
		return provider.TurnResult{AssistantText: "not authorized"}, nil
	case "timeout":
		return provider.TurnResult{}, context.DeadlineExceeded
	case "empty":
		return provider.TurnResult{}, errors.New("read failed: /private/path?key=private-value")
	default:
		return provider.TurnResult{AssistantText: "part "}, errors.New("provider failed: private-value")
	}
}

func TestTurnHistoryAfterFailureOrStop(t *testing.T) {
	for _, tc := range []struct {
		mode, outcome, notice string
		partial               bool
	}{
		{"stop", "cancelled", "停止", true},
		{"revoked", "cancelled", "授权", false},
		{"late", "cancelled", "授权", false},
		{"fail", "failed", "失败", true},
		{"empty", "failed", "读取", false},
		{"timeout", "failed", "超时", true},
	} {
		t.Run(tc.mode, func(t *testing.T) {
			s, _, dir, _, _ := newPolicyFixture(t)
			p := &historyProvider{mode: tc.mode, orderedAgent: orderedAgent{started: make(chan string)}}
			s.registry = provider.NewRegistry(p)
			id := s.store.Create("unit", "delivery", dir, "").ID
			d, _ := s.loadAnySession(id)
			r, _, _ := s.dispatchChatTurn(id, d, p, dir, "one task", "", "", "mobile", nil, nil, "owner")
			if r == nil {
				t.Fatal("not registered")
			}
			defer r.cancel()
			select {
			case <-p.started:
			case <-time.After(3 * time.Second):
				t.Fatal("did not start")
			}
			switch tc.mode {
			case "stop":
				if _, ok := s.cancelTask(taskActor{device: "owner"}, d, r.runID); !ok {
					t.Fatal("stop rejected")
				}
			case "revoked", "late":
				if err := s.setAccess(dir, "view"); err != nil {
					t.Fatal(err)
				}
			}
			waitRunEnd(t, s, id)
			if r.outcome != tc.outcome || r.answer != "" {
				t.Fatalf("unexpected outcome %q", r.outcome)
			}
			assertTurnHistory(t, s, id, r)
			saved, _ := s.store.Get(id)
			reply := saved.Messages[1]
			if !strings.Contains(reply.Content, tc.notice) || strings.Contains(reply.Content, "private") ||
				strings.Contains(reply.Content, "not authorized") || strings.Contains(reply.Content, "part two") != tc.partial ||
				(!tc.partial && (strings.Contains(reply.Content, "part") || len(reply.ToolSteps) > 0 || reply.Thought != "")) {
				t.Fatalf("unsafe or incomplete history: %+v", reply)
			}
		})
	}
}
