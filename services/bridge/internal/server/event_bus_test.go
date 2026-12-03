package server

import (
	"bufio"
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestEventBusPublishesRunAndQueueLifecycle(t *testing.T) {
	s := &Server{}
	ch, unsub := s.bus().subscribe()
	defer unsub()

	run := newDetachedRun("sess-1", "", "hi", func() {})
	s.registerRun(run)
	s.enqueueTurn("sess-1", QueuedTurn{Prompt: "next", Source: "mobile"})
	_, _ = s.popQueue("sess-1")
	s.unregisterRun(run)

	want := []string{"session_started", "queue_changed", "queue_changed", "session_finished"}
	for _, wt := range want {
		select {
		case evt := <-ch:
			if evt.Type != wt || evt.SessionID != "sess-1" {
				t.Fatalf("got %+v, want type=%s session=sess-1", evt, wt)
			}
		case <-time.After(time.Second):
			t.Fatalf("timeout waiting for event %s", wt)
		}
	}
}

func TestLocalEventsSSEStreamsConnectedAndLiveEvent(t *testing.T) {
	s := &Server{}
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		s.handleLocalEvents(w, r)
	}))
	defer ts.Close()

	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	req, _ := http.NewRequestWithContext(ctx, http.MethodGet, ts.URL, nil)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatalf("GET /local/events failed: %v", err)
	}
	defer resp.Body.Close()

	sc := bufio.NewScanner(resp.Body)
	readEvt := func() HubEvent {
		for sc.Scan() {
			ln := sc.Text()
			if strings.HasPrefix(ln, "data: ") {
				var e HubEvent
				if err := json.Unmarshal([]byte(strings.TrimPrefix(ln, "data: ")), &e); err != nil {
					t.Fatalf("bad event json: %v", err)
				}
				return e
			}
		}
		t.Fatalf("stream ended early: %v", sc.Err())
		return HubEvent{}
	}

	first := readEvt()
	if first.Type != "connected" {
		t.Fatalf("expected connected, got %+v", first)
	}
	s.emitHubEvent(HubEvent{Type: "session_started", SessionID: "s99", Running: true})
	second := readEvt()
	if second.Type != "session_started" || second.SessionID != "s99" || !second.Running {
		t.Fatalf("unexpected second event: %+v", second)
	}
}
