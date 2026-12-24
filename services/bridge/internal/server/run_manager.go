package server

import (
	"context"
	"fmt"
	"sync"
	"time"

	"github.com/google/uuid"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/telegrambot"
)

// Retain terminal metadata only, to reconcile a missed event after reconnect.
type turnResult struct {
	alias     string
	SessionID string `json:"sessionId"`
	RemoteID  string `json:"remoteSessionId,omitempty"`
	RunID     string `json:"runId"`
	Outcome   string `json:"outcome"`
	cursor    int64
}

type detachedRun struct {
	tg                    *telegrambot.Job
	dir, provider, source string
	required              accessLevel
	started               time.Time
	binding, notify       context.Context
	answer                string
	// assigned under s.mu after a newly created session gets a native ID
	nativeID string

	runID    string
	outcome  string
	id       string
	remoteID string
	prompt   string
	cancel   context.CancelFunc

	mu       sync.Mutex
	events   []provider.StreamEvent
	subs     map[chan provider.StreamEvent]struct{}
	finished bool
}

func newDetachedRun(id, remoteID, prompt string, cancel context.CancelFunc) *detachedRun {
	r := &detachedRun{
		runID: uuid.NewString(), started: time.Now(), nativeID: remoteID,
		id:       id,
		remoteID: remoteID,
		prompt:   prompt,
		cancel:   cancel,
		subs:     make(map[chan provider.StreamEvent]struct{}),
	}
	if prompt != "" {
		r.events = append(r.events, provider.StreamEvent{Type: "user_prompt", Text: prompt})
	}
	return r
}

func (r *detachedRun) publish(evt provider.StreamEvent) {
	r.mu.Lock()
	if r.finished {
		r.mu.Unlock()
		return
	}
	// Coalesce consecutive delta and thought events in replay buffer to keep memory small
	// and prevent long reasoning streams from exhausting the 256-slot replay buffer.
	if evt.Type == "delta" && len(r.events) > 0 && r.events[len(r.events)-1].Type == "delta" {
		r.events[len(r.events)-1].Text += evt.Text
	} else if evt.Type == "thought" && len(r.events) > 0 && r.events[len(r.events)-1].Type == "thought" {
		if len(r.events[len(r.events)-1].Text) < 16*1024 {
			r.events[len(r.events)-1].Text += evt.Text
		}
	} else if len(r.events) < 256 {
		r.events = append(r.events, evt)
	} else if evt.Type == "delta" || evt.Type == "tool" || evt.Type == "session" {
		// Preserve critical tail events even if replay buffer reached capacity.
		r.events = append(r.events[1:], evt)
	}
	for ch := range r.subs {
		select {
		case ch <- evt:
		default:
		}
	}
	r.mu.Unlock()
}

func (r *detachedRun) finish(finalEvt provider.StreamEvent) {
	r.mu.Lock()
	if r.finished {
		r.mu.Unlock()
		return
	}
	if finalEvt.Outcome == "" {
		finalEvt.Outcome = "failed"
		if finalEvt.Type == "done" {
			finalEvt.Outcome = "succeeded"
		}
	}
	finalEvt.RunID = r.runID
	r.outcome = finalEvt.Outcome
	r.events = append(r.events, finalEvt)
	r.finished = true
	for ch := range r.subs {
		select {
		case ch <- finalEvt:
		default:
		}
		close(ch)
		delete(r.subs, ch)
	}
	r.mu.Unlock()
}

func (r *detachedRun) subscribe() (replay []provider.StreamEvent, ch chan provider.StreamEvent, done bool) {
	r.mu.Lock()
	defer r.mu.Unlock()
	replay = append([]provider.StreamEvent(nil), r.events...)
	if r.finished {
		return replay, nil, true
	}
	ch = make(chan provider.StreamEvent, 64)
	r.subs[ch] = struct{}{}
	return replay, ch, false
}

func (r *detachedRun) unsubscribe(ch chan provider.StreamEvent) {
	if ch == nil {
		return
	}
	r.mu.Lock()
	delete(r.subs, ch)
	r.mu.Unlock()
}

func (s *Server) registerRun(run *detachedRun) {
	s.mu.Lock()
	if s.runs == nil {
		s.runs = make(map[string]*detachedRun)
	}
	if run.id != "" {
		s.runs[run.id] = run
	}
	if run.remoteID != "" {
		s.runs[run.remoteID] = run
	}
	s.mu.Unlock()
	s.emitHubEvent(HubEvent{
		Type:      "session_started",
		RunID:     run.runID,
		SessionID: run.id,
		Running:   true,
	})
}

func (s *Server) unregisterRun(run *detachedRun) {
	run.mu.Lock()
	outcome := run.outcome
	run.mu.Unlock()
	s.mu.Lock()
	if outcome != "" {
		if len(s.recentRuns) >= eventHistoryLimit {
			s.recentRuns = s.recentRuns[1:]
		}
		// The cursor is host-local. Even rapid turns sharing a clock tick
		// must have distinct positions in the completion log.
		cursor := time.Now().UnixMicro()
		if n := len(s.recentRuns); n > 0 && cursor <= s.recentRuns[n-1].cursor {
			cursor = s.recentRuns[n-1].cursor + 1
		}
		s.recentRuns = append(s.recentRuns, turnResult{
			SessionID: run.id, RemoteID: run.nativeID, alias: run.remoteID, RunID: run.runID, Outcome: outcome, cursor: cursor,
		})
	}
	s.sessionsAt = time.Time{}
	if s.runs[run.id] == run {
		delete(s.runs, run.id)
	}
	if run.remoteID != "" && s.runs[run.remoteID] == run {
		delete(s.runs, run.remoteID)
	}
	s.mu.Unlock()
	s.emitHubEvent(HubEvent{
		Type:      "session_finished",
		RunID:     run.runID,
		Outcome:   outcome,
		SessionID: run.id,
		Running:   false,
	})
	go s.captureSessionCheckpointAsync(run.id, "Turn 完成自动快照")
}

func (s *Server) getRun(id, remoteID string) *detachedRun {
	s.mu.RLock()
	defer s.mu.RUnlock()
	if run, ok := s.runs[id]; ok {
		return run
	}
	if remoteID != "" {
		if run, ok := s.runs[remoteID]; ok {
			return run
		}
	}
	return nil
}

// tryRegisterRunOrEnqueue atomically checks whether a session already has an
// active run. If idle, it registers run and emits session_started. If busy and
// qItem is non-nil, it appends qItem to the server queue under the same lock
// and emits queue_changed, eliminating TOCTOU races across mobile/desktop.
func (s *Server) tryRegisterRunOrEnqueue(run *detachedRun, qItem *QueuedTurn) (registered bool, queueSnap []QueuedTurn) {
	s.mu.Lock()
	active := s.runs[run.id]
	if active == nil && run.remoteID != "" {
		active = s.runs[run.remoteID]
	}
	if active != nil {
		run.id = active.id
	}
	busy := active != nil || len(s.queues[run.id]) > 0
	if busy {
		if qItem != nil {
			item := *qItem
			if item.ID == "" {
				item.ID = fmt.Sprintf("sq_%d_%d", time.Now().UnixMilli(), queueSeq.Add(1))
			}
			if item.CreatedAt.IsZero() {
				item.CreatedAt = time.Now()
			}
			if s.queues == nil {
				s.queues = make(map[string][]QueuedTurn)
			}
			s.queues[run.id] = append(s.queues[run.id], item)
			queueSnap = append([]QueuedTurn(nil), s.queues[run.id]...)
			s.mu.Unlock()
			s.emitHubEvent(HubEvent{
				Type:       "queue_changed",
				SessionID:  run.id,
				QueueCount: len(queueSnap),
				Source:     item.Source,
			})
			return false, queueSnap
		}
		s.mu.Unlock()
		return false, nil
	}
	if s.runs == nil {
		s.runs = make(map[string]*detachedRun)
	}
	if run.id != "" {
		s.runs[run.id] = run
	}
	if run.remoteID != "" {
		s.runs[run.remoteID] = run
	}
	s.mu.Unlock()
	s.emitHubEvent(HubEvent{
		Type:      "session_started",
		RunID:     run.runID,
		SessionID: run.id,
		Running:   true,
	})
	return true, nil
}

// tryPopQueueAndRegisterRun atomically verifies the session is idle, pops the
// next queued turn, and registers its detachedRun in one critical section.
func (s *Server) tryPopQueueAndRegisterRun(
	id, remoteID string,
	makeRun func(QueuedTurn) *detachedRun,
) (*detachedRun, QueuedTurn, bool) {
	s.mu.Lock()
	if s.runs[id] != nil || (remoteID != "" && s.runs[remoteID] != nil) {
		s.mu.Unlock()
		return nil, QueuedTurn{}, false
	}
	q := s.queues[id]
	if len(q) == 0 {
		s.mu.Unlock()
		return nil, QueuedTurn{}, false
	}
	head := q[0]
	remCount := len(q) - 1
	if len(q) == 1 {
		delete(s.queues, id)
	} else {
		s.queues[id] = append([]QueuedTurn(nil), q[1:]...)
	}
	run := makeRun(head)
	if s.runs == nil {
		s.runs = make(map[string]*detachedRun)
	}
	if run.id != "" {
		s.runs[run.id] = run
	}
	if run.remoteID != "" {
		s.runs[run.remoteID] = run
	}
	s.mu.Unlock()
	s.emitHubEvent(HubEvent{
		Type:       "queue_changed",
		SessionID:  id,
		QueueCount: remCount,
		Source:     head.Source,
	})
	s.emitHubEvent(HubEvent{
		Type:      "session_started",
		RunID:     run.runID,
		SessionID: run.id,
		Running:   true,
	})
	return run, head, true
}

// Native IDs are only aliases within their provider and working directory.
func runAlias(provider, dir, remote string) string {
	if remote == "" || provider == "" {
		return remote
	}
	return provider + "\x00" + pathKey(dir) + "\x00" + remote
}
func (s *Server) bindNativeRun(run *detachedRun, raw string) {
	if raw == "" {
		return
	}
	alias := runAlias(run.provider, run.dir, raw)
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.runs[run.id] != run || (s.runs[alias] != nil && s.runs[alias] != run) {
		return
	}
	if run.remoteID != "" && s.runs[run.remoteID] == run {
		delete(s.runs, run.remoteID)
	}
	run.nativeID, run.remoteID = raw, alias
	s.runs[alias] = run
}
func (s *Server) approvalRun(id, providerID string) (*detachedRun, bool) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	var chosen *detachedRun
	for _, run := range s.runs {
		if run.id != id && run.nativeID != id {
			continue
		}
		if providerID != "" && run.provider != "" && run.provider != providerID {
			continue
		}
		if chosen != nil && chosen != run {
			return nil, false
		}
		chosen = run
	}
	return chosen, true
}
