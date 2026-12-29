package server

import (
	"context"
	"fmt"
	"sync/atomic"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/telegrambot"
)

type QueuedTurn struct {
	device           string
	CanRemove        bool `json:"canRemove"`
	Interrupted      bool `json:"interrupted,omitempty"`
	WasRunning       bool `json:"wasRunning,omitempty"`
	tg               *telegrambot.Job
	ceiling          accessLevel
	dir, provider    string
	origin, nativeID string
	binding, notify  context.Context
	ID               string    `json:"id"`
	Prompt           string    `json:"prompt"`
	Model            string    `json:"model,omitempty"`
	ReasoningEffort  string    `json:"reasoningEffort,omitempty"`
	Source           string    `json:"source,omitempty"`
	CreatedAt        time.Time `json:"createdAt"`
}

var queueSeq atomic.Int64

func (s *Server) enqueueTurn(sessionID string, item QueuedTurn) []QueuedTurn {
	if item.ID == "" {
		item.ID = fmt.Sprintf("sq_%d_%d", time.Now().UnixMilli(), queueSeq.Add(1))
	}
	if item.CreatedAt.IsZero() {
		item.CreatedAt = time.Now()
	}
	s.mu.Lock()
	if s.queues == nil {
		s.queues = make(map[string][]QueuedTurn)
	}
	s.queues[sessionID] = append(s.queues[sessionID], item)
	out := append([]QueuedTurn(nil), s.queues[sessionID]...)
	s.mu.Unlock()
	s.emitHubEvent(HubEvent{
		Type:       "queue_changed",
		SessionID:  sessionID,
		QueueCount: len(out),
		Source:     item.Source,
	})
	return out
}

func (s *Server) listQueue(sessionID string) []QueuedTurn {
	sessionID = s.canonicalSessionID(sessionID)
	s.mu.RLock()
	defer s.mu.RUnlock()
	if len(s.queues[sessionID]) == 0 {
		return nil
	}
	return append([]QueuedTurn(nil), s.queues[sessionID]...)
}

func (s *Server) popQueue(sessionID string) (QueuedTurn, bool) {
	s.mu.Lock()
	q := s.queues[sessionID]
	if len(q) == 0 {
		s.mu.Unlock()
		return QueuedTurn{}, false
	}
	head := q[0]
	remCount := len(q) - 1
	if len(q) == 1 {
		delete(s.queues, sessionID)
	} else {
		s.queues[sessionID] = append([]QueuedTurn(nil), q[1:]...)
	}
	s.mu.Unlock()
	s.emitHubEvent(HubEvent{
		Type:       "queue_changed",
		SessionID:  sessionID,
		QueueCount: remCount,
		Source:     head.Source,
	})
	return head, true
}

func (s *Server) removeQueuedTurn(sessionID, qid string) []QueuedTurn {
	s.mu.Lock()
	if qid == "" {
		delete(s.queues, sessionID)
		s.saveQueueLocked()
		s.mu.Unlock()
		s.emitHubEvent(HubEvent{Type: "queue_changed", SessionID: sessionID, QueueCount: 0})
		return nil
	}
	q := s.queues[sessionID]
	if len(q) == 0 {
		s.mu.Unlock()
		return nil
	}
	next := make([]QueuedTurn, 0, len(q))
	for _, it := range q {
		if it.ID != qid {
			next = append(next, it)
		}
	}
	if len(next) == 0 {
		delete(s.queues, sessionID)
		s.mu.Unlock()
		s.emitHubEvent(HubEvent{Type: "queue_changed", SessionID: sessionID, QueueCount: 0})
		return nil
	}
	s.queues[sessionID] = next
	out := append([]QueuedTurn(nil), next...)
	s.mu.Unlock()
	s.emitHubEvent(HubEvent{Type: "queue_changed", SessionID: sessionID, QueueCount: len(out)})
	return out
}
