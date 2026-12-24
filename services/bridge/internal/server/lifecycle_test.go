package server

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
)

func TestProjectBusyDeletionAndStaleAdmission(t *testing.T) {
	s, agent, a, _, _ := newPolicyFixture(t)
	id := s.store.Create("unit", "busy", a, "").ID
	sess, _ := s.loadAnySession(id)
	dispatch := func() (*detachedRun, bool, []QueuedTurn) {
		return s.dispatchOrEnqueueTurn(id, sess, agent, a, "turn", "", "", "desktop")
	}
	run, _, _ := dispatch()
	select {
	case <-agent.started:
	case <-time.After(3 * time.Second):
		t.Fatal("timeout")
	}
	_, queued, _ := dispatch()
	if status, _ := s.deleteIdleSession(id); !queued || status != 409 || !s.store.Has(id) {
		t.Fatal("deleted while busy")
	}
	s.removeQueuedTurn(id, "")
	run.cancel()
	waitRunEnd(t, s, id)
	if code, msg := s.deleteIdleSession(id); code != 200 {
		t.Fatal(code, msg)
	}
	if r, q, _ := dispatch(); r != nil || q || len(s.listQueue(id)) > 0 || s.store.Has(id) {
		t.Fatal("resurrected deleted session")
	}
}

func TestProjectSlowStreamNoGaps(t *testing.T) {
	for _, n := range []int{63, 64, 80, 2048} {
		_, cancel := context.WithCancel(context.Background())
		run := newDetachedRun("id", "", "", cancel)
		_, slow, _ := run.subscribe()
		_, fast, _ := run.subscribe()
		for i := 0; i < n; i++ {
			run.publish(provider.StreamEvent{Type: "delta", Text: "x"})
			e := <-fast
			if e.Seq != uint64(i+1) || e.Text != "x" {
				t.Fatal("fast reader stalled")
			}
		}
		run.finish(provider.StreamEvent{Type: "done"})
		var text strings.Builder
		var seq uint64
		terminal := false
		for e := range slow {
			if e.Seq != seq+1 || terminal {
				t.Fatal("gap or duplicate", seq, e.Seq)
			}
			seq = max(e.Seq, e.Through)
			text.WriteString(e.Text)
			terminal = e.Type == "done" && e.Outcome == "succeeded"
		}
		if text.Len() != n || !terminal || seq != uint64(n+1) || (<-fast).Type != "done" {
			t.Fatal(n, "incomplete response")
		}
		run.unsubscribe(slow)
		run.unsubscribe(fast)
		cancel()
	}
}

func TestProjectStreamReplayCompactsProgressWithoutLosingText(t *testing.T) {
	run := newDetachedRun("s", "", "input", nil)
	for i := 0; i < 1200; i++ {
		run.publish(provider.StreamEvent{Type: "delta", Text: "d"})
		run.publish(provider.StreamEvent{Type: "tool", ToolName: "test"})
	}
	run.finish(provider.StreamEvent{Type: "done"})
	events, _, done := run.subscribe()
	var cursor uint64
	var text strings.Builder
	for _, e := range events {
		if e.Seq != cursor+1 {
			t.Fatal("replay gap", cursor, e.Seq)
		}
		cursor = max(e.Seq, e.Through)
		if e.Type == "delta" {
			text.WriteString(e.Text)
		}
	}
	if !done || cursor != 2402 || text.Len() != 1200 || len(events) > 257 || events[0].Type != "user_prompt" {
		t.Fatal("incomplete replay")
	}
}

func TestProjectBlockedReaderRequiresReplay(t *testing.T) {
	run := newDetachedRun("s", "", "", nil)
	_, ch, _ := run.subscribe()
	defer run.unsubscribe(ch)
	for i := 0; i < 1300; i++ {
		run.publish(provider.StreamEvent{Type: "tool", ToolName: "test"})
	}
	run.publish(provider.StreamEvent{Type: "delta", Text: "final"})
	run.finish(provider.StreamEvent{Type: "done"})
	for e := range ch {
		if e.Type == "done" {
			t.Fatal("partial delivery looked complete")
		}
	}
	replay, _, done := run.subscribe()
	if !done || replay[len(replay)-2].Text != "final" || replay[len(replay)-1].Type != "done" {
		t.Fatal("unable to reconcile terminal state")
	}
}

func TestProjectTurnStorageFailure(t *testing.T) {
	for _, stage := range []string{"prompt", "answer"} {
		t.Run(stage, func(t *testing.T) {
			s, agent, dir, _, _ := newPolicyFixture(t)
			id := s.store.Create("unit", "test", dir, "").ID
			sess, _ := s.loadAnySession(id)
			block := func() {
				if err := os.Mkdir(filepath.Join(filepath.Dir(s.accessPath), "sessions.json.bak"), 0700); err != nil {
					t.Fatal(err)
				}
			}
			if stage == "prompt" {
				block()
			}
			run, _, _ := s.dispatchOrEnqueueTurn(id, sess, agent, dir, "test", "", "", "desktop")
			defer run.cancel()
			want := "未启动"
			count := 0
			if stage == "answer" {
				select {
				case <-agent.started:
				case <-time.After(3 * time.Second):
					t.Fatal("timeout")
				}
				// The agent is running. Force the next backup write to fail.
				if err := os.Remove(filepath.Join(filepath.Dir(s.accessPath), "sessions.json.bak")); err != nil {
					t.Fatal(err)
				}
				block()
				want = "勿重复执行"
				count = 1
			}
			agent.release <- struct{}{}
			waitRunEnd(t, s, id)
			replay, _, done := run.subscribe()
			if !done || len(replay) == 0 {
				t.Fatal("no terminal event")
			}
			last := replay[len(replay)-1]
			saved, _ := s.store.Get(id)
			if last.Type != "error" || last.Outcome != "failed" || !strings.Contains(last.Text, want) || len(agent.started) != 0 || len(saved.Messages) != count {
				t.Fatalf("wrong outcome %+v, %d saved messages", last, len(saved.Messages))
			}
		})
	}
}

func TestProjectRestoreExcludesOverlappingTurns(t *testing.T) {
	s, agent, a, b, _ := newPolicyFixture(t)
	id := s.store.Create("unit", "restore", a, "").ID
	other := s.store.Create("unit", "other session", a, "").ID
	unrelated := s.store.Create("unit", "other project", b, "").ID
	start := func(sid, dir string) (*detachedRun, bool) {
		sess, _ := s.loadAnySession(sid)
		run, queued, _ := s.dispatchOrEnqueueTurn(sid, sess, agent, dir, "test", "", "", "desktop")
		return run, queued
	}
	if !overlapsWorkspace(a, filepath.Join(a, "child")) || !overlapsWorkspace(filepath.Dir(a), a) || overlapsWorkspace(a, a+"-other") {
		t.Fatal("wrong project overlap")
	}
	// The handler passes the resolved directory, not the (possibly 8.3)
	// spelling supplied by TempDir on Windows.
	dir, err := s.resolveSessionGitDir(id)
	if err != nil || pathKey(dir) != pathKey(canonicalDir(a)) {
		t.Fatalf("bad session path %q %q %v", dir, a, err)
	}
	if _, err = s.reserveRestore(id, canonicalDir(b)); err == nil {
		t.Fatal("accepted a changed session directory")
	}
	release, err := s.reserveRestore(id, dir)
	if err != nil {
		t.Fatal(err)
	}
	if code, _ := s.deleteIdleSession(id); code != 409 {
		t.Fatal("deleted while restoring")
	}
	if r, q := start(other, a); r != nil || q || len(s.listQueue(other)) != 0 {
		t.Fatal("started or queued in restoring directory")
	}
	if _, err = s.reserveRestore(other, dir); err == nil {
		t.Fatal("concurrent restore")
	}
	r, _ := start(unrelated, b)
	if r == nil {
		t.Fatal("blocked independent project")
	}
	r.cancel()
	waitRunEnd(t, s, unrelated)
	release()
	r, _ = start(other, a)
	if r == nil {
		t.Fatal("failed to release directory")
	}
	if _, err = s.reserveRestore(id, a); err == nil {
		t.Fatal("restored while another session was running")
	}
	r.cancel()
	waitRunEnd(t, s, other)
}
