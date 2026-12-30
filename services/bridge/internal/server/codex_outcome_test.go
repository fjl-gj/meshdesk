package server

import (
	"context"
	"encoding/json"
	"fmt"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
)

// Hold an actual registered turn open until the other clients have queued
// their messages. No real provider, credentials or project are involved.
type codexOutcomeAgent struct {
	started chan struct{}
	result  error
}

func (*codexOutcomeAgent) ID() string { return "codex" }
func (*codexOutcomeAgent) Info() provider.ProviderInfo {
	return provider.ProviderInfo{ID: "codex", Available: true}
}
func (p *codexOutcomeAgent) RunTurn(ctx context.Context, req provider.TurnRequest, emit func(provider.StreamEvent)) (provider.TurnResult, error) {
	if req.Prompt == "first" {
		close(p.started)
		if p.result == provider.ErrCodexStopUnconfirmed {
			<-ctx.Done()
			return provider.TurnResult{}, fmt.Errorf("%w: %w", p.result, ctx.Err())
		}
		emit(provider.StreamEvent{Type: "delta", Text: "partial"})
		return provider.TurnResult{AssistantText: "partial"}, p.result
	}
	return provider.TurnResult{AssistantText: "independent"}, nil
}

func TestNativeCodexStopHoldsOnlyAffectedQueue(t *testing.T) {
	s, _, a, b, _ := newPolicyFixture(t)
	p := &codexOutcomeAgent{started: make(chan struct{}), result: provider.ErrCodexStopUnconfirmed}
	s.registry = provider.NewRegistry(p)
	s.queuePath = filepath.Join(t.TempDir(), "queue.json")
	id := s.store.Create("codex", "uncertain", a, "").ID
	other := s.store.Create("codex", "independent", b, "").ID
	d, _ := s.loadAnySession(id)
	run, _, _ := s.dispatchChatTurn(id, d, p, a, "first", "", "", "mobile", nil, nil, "owner")
	if run == nil {
		t.Fatal("not registered")
	}
	defer run.cancel()
	select {
	case <-p.started:
	case <-time.After(3 * time.Second):
		t.Fatal("did not reach provider")
	}
	for _, source := range []string{"desktop", "mobile", "weixin"} {
		if _, queued, _ := s.dispatchChatTurn(id, d, p, a, source, "", "", source, nil, nil, "owner"); !queued {
			t.Fatalf("%s not queued", source)
		}
	}
	if code, ok := s.cancelTask(taskActor{device: "owner"}, d, "stale"); ok || code != 409 {
		t.Fatal("stale stop accepted")
	}
	if _, ok := s.cancelTask(taskActor{device: "owner"}, d, run.runID); !ok {
		t.Fatal("owner could not stop its own run")
	}
	waitRunEnd(t, s, id)
	if run.outcome != "failed" || !strings.Contains(run.events[len(run.events)-1].Text, "未确认") {
		t.Fatal("uncertain stop reported as confirmed", run.outcome)
	}
	if len(s.listQueue(id)) != 0 || len(s.interrupted[id]) != 3 || s.advanceQueue(id, nil, "") {
		t.Fatal("uncertain work must not start its successor")
	}
	restarted := &Server{}
	restarted.loadQueueLocked(s.queuePath)
	if len(restarted.interrupted[id]) != 3 || len(restarted.queues[id]) != 0 {
		t.Fatal("held queue not recoverable on restart")
	}
	for _, q := range restarted.interrupted[id] {
		if !q.Interrupted || q.binding != nil || q.tg != nil {
			t.Fatal("a recovery draft retained execution rights")
		}
	}
	d2, _ := s.loadAnySession(other)
	next, _, _ := s.dispatchOrEnqueueTurn(other, d2, p, b, "other", "", "", "desktop")
	if next == nil {
		t.Fatal("blocked unrelated project")
	}
	waitRunEnd(t, s, other)
	if next.outcome != "succeeded" {
		t.Fatal(next.outcome)
	}
}

func TestNativeCodexInterruptedKeepsPartialAnswer(t *testing.T) {
	s, _, a, _, _ := newPolicyFixture(t)
	p := &codexOutcomeAgent{started: make(chan struct{}), result: provider.ErrCodexInterrupted}
	s.registry = provider.NewRegistry(p)
	id := s.store.Create("codex", "partial reply", a, "").ID
	d, _ := s.loadAnySession(id)
	r, _, _ := s.dispatchOrEnqueueTurn(id, d, p, a, "first", "", "", "desktop")
	if r == nil {
		t.Fatal("not registered")
	}
	waitRunEnd(t, s, id)
	if r.outcome != "cancelled" || r.events[len(r.events)-1].Type != "error" || r.answer != "" {
		t.Fatal("partial output reported as a completed answer")
	}
	saved, _ := s.store.Get(id)
	if len(saved.Messages) != 2 || !strings.Contains(saved.Messages[1].Content, "partial") ||
		!strings.Contains(saved.Messages[1].Content, "中断") {
		t.Fatal("interrupted answer missing or unlabelled")
	}
	assertTurnHistory(t, s, id, r)
}

// Check the wire format, including two indistinguishable prompts and answers.
// A client must not assign the latest run to an earlier message.
func TestSessionIdentityReopenRepeatedTurns(t *testing.T) {
	s, _, a, _, _ := newPolicyFixture(t)
	p := &codexOutcomeAgent{}
	s.registry = provider.NewRegistry(p)
	id := s.store.Create("codex", "history", a, "").ID
	var runs []*detachedRun
	for i := 0; i < 2; i++ {
		d, _ := s.loadAnySession(id)
		r, _, _ := s.dispatchOrEnqueueTurn(id, d, p, a, "same", "", "", "mobile")
		if r == nil {
			t.Fatal("turn not registered")
		}
		waitRunEnd(t, s, id)
		if r.outcome != "succeeded" {
			t.Fatalf("unexpected outcome %q", r.outcome)
		}
		runs = append(runs, r)
	}
	if runs[0].runID == runs[1].runID {
		t.Fatal("reused run ID")
	}
	assertTurnHistory(t, s, id, runs...)
}

func assertTurnHistory(t *testing.T, s *Server, id string, runs ...*detachedRun) {
	t.Helper()
	d, ok := s.loadAnySession(id)
	if !ok {
		t.Fatal("missing session")
	}
	data, err := json.Marshal(d.Messages)
	if err != nil {
		t.Fatal(err)
	}
	var rows []map[string]any
	if err := json.Unmarshal(data, &rows); err != nil || len(rows) != 2*len(runs) {
		t.Fatalf("invalid message history: %s", data)
	}
	for i, run := range runs {
		question, answer := rows[i*2], rows[i*2+1]
		if run.runID == "" || question["runId"] != run.runID || question["outcome"] != nil ||
			answer["runId"] != run.runID || answer["outcome"] != run.outcome {
			t.Fatalf("turn %d has no matching execution receipt: %s", i, data)
		}
	}
}
