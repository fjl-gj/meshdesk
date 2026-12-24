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

func TestSnapshotReplaysAllTurnsAfterCursor(t *testing.T) {
	s := &Server{sessionsCache: []discovery.SessionSummary{{ID: "id"}}, sessionsAt: time.Now()}
	s.recentRuns = make([]turnResult, eventHistoryLimit)
	var cursor int64
	for i := 0; i < 3; i++ {
		run := newDetachedRun("id", "alias", "hidden", func() {})
		run.finish(provider.StreamEvent{Type: "done", Outcome: "succeeded"})
		s.unregisterRun(run)
		if i == 0 {
			s.mu.Lock()
			s.sessionsAt = time.Now()
			s.mu.Unlock()
			_, old, c := s.sessionSnapshot(-1)
			if len(old) != 0 || c == 0 {
				t.Fatal("baseline replayed historical results")
			}
			cursor = c
		}
	}
	s.mu.Lock()
	s.sessionsAt = time.Now()
	s.mu.Unlock()
	rows, turns, next := s.sessionSnapshot(cursor)
	if len(turns) != 2 || turns[0].RunID == turns[1].RunID || rows[0].RunID != turns[1].RunID || next <= cursor {
		t.Fatal("rapid turns lost")
	}
	_, dup, _ := s.sessionSnapshot(next)
	_, bounded, _ := s.sessionSnapshot(0)
	if len(dup) != 0 || len(bounded) != 3 || len(s.recentRuns) != eventHistoryLimit {
		t.Fatal("invalid replay bounds")
	}
}
