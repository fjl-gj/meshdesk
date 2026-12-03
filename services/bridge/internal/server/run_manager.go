package server

import (
	"context"
	"sync"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
)

type detachedRun struct {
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
	// Coalesce consecutive delta events in replay buffer to keep memory small
	if evt.Type == "delta" && len(r.events) > 0 && r.events[len(r.events)-1].Type == "delta" {
		r.events[len(r.events)-1].Text += evt.Text
	} else if len(r.events) < 256 {
		r.events = append(r.events, evt)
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
		SessionID: run.id,
		Running:   true,
	})
}

func (s *Server) unregisterRun(run *detachedRun) {
	s.mu.Lock()
	if s.runs[run.id] == run {
		delete(s.runs, run.id)
	}
	if run.remoteID != "" && s.runs[run.remoteID] == run {
		delete(s.runs, run.remoteID)
	}
	s.mu.Unlock()
	s.emitHubEvent(HubEvent{
		Type:      "session_finished",
		SessionID: run.id,
		Running:   false,
	})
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
