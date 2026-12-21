package server

import (
	"testing"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/discovery"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
)

func TestTurnOutcomeMatchesEventStreamAndPoll(t *testing.T) {
	s := &Server{}
	ch, closeEvents := s.bus().subscribe()
	defer closeEvents()
	previous := ""
	for _, outcome := range []string{"succeeded", "failed", "rejected", "cancelled"} {
		run := newDetachedRun("id", "alias", "fixture", func() {})
		s.registerRun(run)
		start := <-ch
		if start.RunID == "" || start.RunID == previous || start.RunID != run.runID {
			t.Fatal("missing distinct turn ID")
		}
		previous = start.RunID
		poll := func() discovery.SessionSummary {
			s.mu.Lock()
			s.sessionsAt = time.Now()
			s.sessionsCache = []discovery.SessionSummary{{ID: "id"}, {ID: "other", RemoteSessionID: "alias"}}
			s.mu.Unlock()
			rows := s.listMergedSessions()
			if rows[0].RunID != start.RunID || rows[1].RunID != start.RunID || rows[0].Outcome != rows[1].Outcome {
				t.Fatalf("wrong turn or alias: %+v", rows)
			}
			return rows[0]
		}
		if row := poll(); !row.Running || row.Outcome != "" {
			t.Fatal("stale terminal status during new run")
		}
		evt := provider.StreamEvent{Type: "error"}
		if outcome == "succeeded" {
			evt.Type = "done"
		} else if outcome != "failed" {
			evt.Outcome = outcome
		}
		run.finish(evt)
		run.finish(provider.StreamEvent{Type: "done"})
		s.unregisterRun(run)
		end := <-ch
		replay, _, _ := run.subscribe()
		terminal := replay[len(replay)-1]
		row := poll()
		if row.Running || row.Outcome != outcome || end.Outcome != outcome || terminal.Outcome != outcome || terminal.RunID != start.RunID || end.RunID != start.RunID {
			t.Fatalf("%s terminal mismatch: %+v %+v %+v", outcome, row, end, terminal)
		}
	}
}
