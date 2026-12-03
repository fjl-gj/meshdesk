package server

import (
	"context"
	"fmt"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
)

func TestTryRegisterRunOrEnqueueAtomic(t *testing.T) {
	s := &Server{}
	const workers = 12
	var started atomic.Int32
	var queued atomic.Int32
	var wg sync.WaitGroup
	wg.Add(workers)
	for i := 0; i < workers; i++ {
		i := i
		go func() {
			defer wg.Done()
			run := newDetachedRun("sess-race", "remote-race", fmt.Sprintf("p%d", i), func() {})
			ok, _ := s.tryRegisterRunOrEnqueue(run, &QueuedTurn{
				Prompt: fmt.Sprintf("p%d", i),
				Source: "mobile",
			})
			if ok {
				started.Add(1)
			} else {
				queued.Add(1)
			}
		}()
	}
	wg.Wait()
	if started.Load() != 1 || queued.Load() != workers-1 {
		t.Fatalf("expected 1 started and %d queued, got started=%d queued=%d",
			workers-1, started.Load(), queued.Load())
	}
	if q := s.listQueue("sess-race"); len(q) != workers-1 {
		t.Fatalf("expected %d items in queue, got %d", workers-1, len(q))
	}
}

func TestApprovalBrokerNormalizesACPRemoteSessionID(t *testing.T) {
	s := &Server{}
	run := newDetachedRun("agy:uuid-1234", "uuid-1234", "rm -rf /tmp/x", func() {})
	s.registerRun(run)
	defer s.unregisterRun(run)

	done := make(chan bool, 1)
	go func() {
		ok, _ := s.requestApproval(context.Background(), provider.ApprovalPrompt{
			SessionID: "uuid-1234", // raw ACP sessionId without "agy:" prefix
			Reason:    "强制递归删除",
			Command:   "rm -rf /tmp/x",
			RiskLevel: "critical",
		})
		done <- ok
	}()

	deadline := time.Now().Add(time.Second)
	for time.Now().Before(deadline) {
		items := s.listPendingApprovals()
		if len(items) == 1 {
			if items[0].SessionID != "agy:uuid-1234" {
				t.Fatalf("expected canonical sessionId agy:uuid-1234, got %q", items[0].SessionID)
			}
			s.decideApproval(items[0].ID, true)
			break
		}
		time.Sleep(10 * time.Millisecond)
	}
	select {
	case ok := <-done:
		if !ok {
			t.Fatal("expected approved=true")
		}
	case <-time.After(time.Second):
		t.Fatal("timeout waiting for normalized approval")
	}
}
