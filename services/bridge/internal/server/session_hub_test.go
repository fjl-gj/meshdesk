package server

import (
	"context"
	"testing"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
)

func TestDetachedRunMultiSubscriberReplayAndBroadcast(t *testing.T) {
	_, cancel := context.WithCancel(context.Background())
	defer cancel()

	run := newDetachedRun("sess_1", "remote_1", "check tests", cancel)
	run.publish(provider.StreamEvent{Type: "status", Text: "working"})
	run.publish(provider.StreamEvent{Type: "delta", Text: "Hello "})
	run.publish(provider.StreamEvent{Type: "delta", Text: "world"})

	// Late subscriber (e.g. phone reconnecting after lock or Desktop UI opening live session)
	replay, ch, done := run.subscribe()
	defer run.unsubscribe(ch)
	if done {
		t.Fatalf("expected active run, got done")
	}
	if len(replay) != 3 {
		t.Fatalf("expected 3 replayed events (user_prompt, status, coalesced delta), got %d: %+v", len(replay), replay)
	}
	if replay[0].Type != "user_prompt" || replay[0].Text != "check tests" {
		t.Fatalf("unexpected replay[0]: %+v", replay[0])
	}
	if replay[2].Type != "delta" || replay[2].Text != "Hello world" {
		t.Fatalf("expected coalesced delta 'Hello world', got %+v", replay[2])
	}

	// Second subscriber receives subsequent live events simultaneously
	_, ch2, _ := run.subscribe()
	defer run.unsubscribe(ch2)

	run.publish(provider.StreamEvent{Type: "delta", Text: "!"})
	run.finish(provider.StreamEvent{Type: "done"})

	got1 := <-ch
	got2 := <-ch2
	if got1.Text != "!" || got2.Text != "!" {
		t.Fatalf("expected fanout delta '!', got %+v and %+v", got1, got2)
	}
	done1 := <-ch
	done2 := <-ch2
	if done1.Type != "done" || done2.Type != "done" {
		t.Fatalf("expected fanout done, got %+v and %+v", done1, done2)
	}
}

func TestServerSessionQueueFIFOAndRemove(t *testing.T) {
	s := &Server{queues: make(map[string][]QueuedTurn)}
	q1 := s.enqueueTurn("s1", QueuedTurn{Prompt: "step 1", Source: "mobile"})
	if len(q1) != 1 {
		t.Fatalf("expected 1 queued item, got %d", len(q1))
	}
	q2 := s.enqueueTurn("s1", QueuedTurn{Prompt: "step 2", Source: "desktop"})
	if len(q2) != 2 {
		t.Fatalf("expected 2 queued items, got %d", len(q2))
	}
	head, ok := s.popQueue("s1")
	if !ok || head.Prompt != "step 1" {
		t.Fatalf("expected pop 'step 1', got %+v ok=%v", head, ok)
	}
	rem := s.removeQueuedTurn("s1", q2[1].ID)
	if len(rem) != 0 || len(s.listQueue("s1")) != 0 {
		t.Fatalf("expected empty queue after remove, got %+v", rem)
	}
}
