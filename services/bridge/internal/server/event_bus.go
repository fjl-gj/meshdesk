package server

import (
	"encoding/json"
	"fmt"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/e2ee"
)

type HubEvent struct {
	Seq        int64  `json:"seq"`
	Type       string `json:"type"`
	SessionID  string `json:"sessionId,omitempty"`
	RunID      string `json:"runId,omitempty"`
	Outcome    string `json:"outcome,omitempty"`
	Running    bool   `json:"running,omitempty"`
	QueueCount int    `json:"queueCount,omitempty"`
	Source     string `json:"source,omitempty"`
	Title      string `json:"title,omitempty"`
	Timestamp  int64  `json:"ts"`
}

const eventHistoryLimit = 256

type eventBus struct {
	mu      sync.RWMutex
	subs    map[chan HubEvent]struct{}
	history []HubEvent
	seq     atomic.Int64
}

func newEventBus() *eventBus {
	return &eventBus{subs: make(map[chan HubEvent]struct{}), history: make([]HubEvent, 0, eventHistoryLimit)}
}

func (b *eventBus) eventsSince(since int64) []HubEvent {
	if since <= 0 {
		return nil
	}
	b.mu.RLock()
	defer b.mu.RUnlock()
	var out []HubEvent
	for _, ev := range b.history {
		if ev.Seq > since {
			out = append(out, ev)
		}
	}
	return out
}

func (b *eventBus) subscribe() (chan HubEvent, func()) {
	ch := make(chan HubEvent, 64)
	b.mu.Lock()
	b.subs[ch] = struct{}{}
	b.mu.Unlock()
	return ch, func() {
		b.mu.Lock()
		if _, ok := b.subs[ch]; ok {
			delete(b.subs, ch)
			close(ch)
		}
		b.mu.Unlock()
	}
}

func (b *eventBus) publish(evt HubEvent) {
	// Assign the sequence in the same order subscribers and replay see it.
	b.mu.Lock()
	evt.Seq = b.seq.Add(1)
	if evt.Timestamp == 0 {
		evt.Timestamp = time.Now().UnixMilli()
	}
	if len(b.history) >= eventHistoryLimit {
		copy(b.history, b.history[1:])
		b.history[len(b.history)-1] = evt
	} else {
		b.history = append(b.history, evt)
	}
	for ch := range b.subs {
		select {
		case ch <- evt:
		default:
		}
	}
	b.mu.Unlock()
}

func (s *Server) bus() *eventBus {
	s.mu.Lock()
	if s.events == nil {
		s.events = newEventBus()
	}
	b := s.events
	s.mu.Unlock()
	return b
}

func (s *Server) emitHubEvent(evt HubEvent) {
	s.bus().publish(evt)
}

func (s *Server) serveEventStream(w http.ResponseWriter, r *http.Request, encrypted bool) {
	flusher, ok := w.(http.Flusher)
	if !ok {
		writePlainJSON(w, http.StatusInternalServerError, map[string]string{"error": "streaming unsupported"})
		return
	}
	w.Header().Set("Content-Type", "text/event-stream")
	w.Header().Set("Cache-Control", "no-cache")
	w.Header().Set("Connection", "keep-alive")
	w.Header().Set("X-Accel-Buffering", "no")

	key, aad := reqCrypto(r)
	writeEvt := func(evt HubEvent) bool {
		if s.store != nil && evt.SessionID != "" && evt.Type != "session_deleted" {
			a := s.sessionLevel(evt.SessionID)
			if a < view || (strings.HasPrefix(evt.Type, "approval_") && a < control) {
				return true
			}
		}
		plain, err := json.Marshal(evt)
		if err != nil {
			return true
		}
		var out []byte
		if encrypted {
			env, err := e2ee.Encrypt(key, plain, aad)
			if err != nil {
				return false
			}
			out, err = json.Marshal(env)
			if err != nil {
				return false
			}
		} else {
			out = plain
		}
		if evt.Seq > 0 {
			if _, err := fmt.Fprintf(w, "id: %d\ndata: %s\n\n", evt.Seq, out); err != nil {
				return false
			}
		} else {
			if _, err := fmt.Fprintf(w, "data: %s\n\n", out); err != nil {
				return false
			}
		}
		flusher.Flush()
		return true
	}

	var sinceSeq int64
	if raw := strings.TrimSpace(r.URL.Query().Get("since")); raw != "" {
		sinceSeq, _ = strconv.ParseInt(raw, 10, 64)
	} else if raw := strings.TrimSpace(r.Header.Get("Last-Event-ID")); raw != "" {
		sinceSeq, _ = strconv.ParseInt(raw, 10, 64)
	}

	ch, unsub := s.bus().subscribe()
	defer unsub()

	if !writeEvt(HubEvent{Seq: s.bus().seq.Load(), Type: "connected", Timestamp: time.Now().UnixMilli()}) {
		return
	}
	var lastSent int64
	for _, past := range s.bus().eventsSince(sinceSeq) {
		if !writeEvt(past) {
			return
		}
		lastSent = past.Seq
	}

	ticker := time.NewTicker(25 * time.Second)
	defer ticker.Stop()

	for {
		select {
		case <-r.Context().Done():
			return
		case evt, ok := <-ch:
			if !ok {
				return
			}
			if lastSent > 0 && evt.Seq <= lastSent {
				continue
			}
			if !writeEvt(evt) {
				return
			}
		case <-ticker.C:
			if !writeEvt(HubEvent{Type: "heartbeat", Timestamp: time.Now().UnixMilli()}) {
				return
			}
		}
	}
}

func (s *Server) handleEventsE2EE(w http.ResponseWriter, r *http.Request) {
	s.serveEventStream(w, r, true)
}

func (s *Server) handleLocalEvents(w http.ResponseWriter, r *http.Request) {
	s.serveEventStream(w, r, false)
}
