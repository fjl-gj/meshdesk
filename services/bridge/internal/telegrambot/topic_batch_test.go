package telegrambot

import (
	"path/filepath"
	"testing"
	"time"
)

// Restart without a background poller so each batch crosses the normal API
// decoder once, using a mock keyring, fake backend and loopback HTTP only.
func offlineTopics(t *testing.T) (*harness, *Manager, *connection, int64, int64) {
	t.Helper()
	h := paired(t, true)
	a, b := h.open(t, 4, h.b.rows[0]), h.open(t, 5, h.b.rows[1])
	h.m.Stop()
	m := New(h.m.file, "host", h.b)
	t.Cleanup(m.Stop)
	c := m.active.Load()
	if c == nil {
		t.Fatal("could not reload paired connection")
	}
	c.api = h.c.api
	m.state.Since = time.Now().Unix() - 1000
	return h, m, c, a, b
}

func pendingTopics(t *testing.T) (*harness, *Manager, *connection, *Job, *Job) {
	t.Helper()
	h, m, c, a, b := offlineTopics(t)
	for i, th := range []int64{a, a, b} {
		if err := m.process(c, incoming(6+int64(i), th, "fixture")); err != nil {
			t.Fatal(err)
		}
	}
	if len(h.b.jobs) != 3 || !m.TopicCurrent(h.b.jobs[1]) || !m.TopicCurrent(h.b.jobs[2]) {
		t.Fatal("expected current jobs in both topics")
	}
	return h, m, c, h.b.jobs[1], h.b.jobs[2]
}

func TestTelegramOfflineCloseBatch(t *testing.T) {
	for _, mode := range []string{
		"single-storage-failure", "second-storage-failure", "second-healthy",
		"second-foreign", "second-stale", "duplicate", "out-of-order", "pre-pairing",
		"group", "forwarded", "future", "bot", "null",
	} {
		t.Run(mode, func(t *testing.T) {
			h, m, c, j, other := pendingTopics(t)
			a, b := j.Thread, other.Thread
			broken := mode == "second-storage-failure" || mode == "single-storage-failure"
			old := m.file
			if broken {
				m.file = filepath.Join(t.TempDir(), "missing", "config.json")
			}
			initial := m.state.Offset
			closeID := initial + 1
			if mode == "single-storage-failure" {
				closeID = initial
			}
			closed := incoming(closeID, a, "")
			closed.Message.Closed = []byte("{}")
			closed.Message.Date -= 305
			first := incoming(initial, b, "/status")
			switch mode {
			case "second-foreign":
				closed.Message.From.ID++
				closed.Message.Chat.ID++
			case "second-stale":
				closed.ID = initial - 1
			case "duplicate":
				closed.ID = initial
			case "out-of-order":
				first.ID = initial + 2
			case "pre-pairing":
				closed.Message.Date = m.state.Since - 1
			case "group":
				closed.Message.Chat.Type = "group"
			case "forwarded":
				closed.Message.Forward = []byte("{}")
			case "future":
				closed.Message.Date = time.Now().Unix() + 120
			case "bot":
				closed.Message.From.Bot = true
			case "null":
				closed.Message.Closed = []byte("null")
			}
			batch := []update{closed}
			if mode != "single-storage-failure" {
				batch = append([]update{first}, batch...)
			}
			h.updates <- batch
			err := m.receive(t.Context(), c, initial)
			if (err != nil) != broken {
				t.Fatalf("unexpected receive err %v", err)
			}
			allow := m.TopicCurrent(j)
			keep := !broken && mode != "second-healthy"
			if allow != keep {
				t.Errorf("unexpected validation of queued task on topic A: got %v want %v", allow, keep)
			}
			if !m.TopicCurrent(other) {
				t.Fatal("unrelated job blocked")
			}
			if broken {
				if m.state.Offset != initial {
					t.Fatal("premature cursor movement")
				}
				m.file = old
				h.updates <- batch
				if err := m.receive(t.Context(), c, initial); err != nil {
					t.Fatal(err)
				}
				if m.TopicCurrent(j) || !m.TopicCurrent(other) || m.state.Offset != closeID+1 {
					t.Fatal("retry did not converge")
				}
			}
		})
	}
}

func TestTelegramOfflineResumeAfterStorageFailure(t *testing.T) {
	for _, kind := range []string{"switch", "expired-open", "new", "retry-after-close", "failed-reselection"} {
		t.Run(kind, func(t *testing.T) {
			h, m, c, a, b := offlineTopics(t)
			file := m.file
			if err := m.save(); err != nil {
				t.Fatal(err)
			}
			key := m.button(a, "switch", action{kind: "open", target: target(h.b.rows[1])}).Data
			u := incoming(6, a, "/use@FixtureBot 2")
			u.Message.Date -= 305
			switch kind {
			case "new":
				u.Message.Text = "新建"
			case "expired-open":
				prev := m.actions[key]
				prev.expires = time.Now().Add(-time.Minute)
				m.actions[key] = prev
				u = pressed(6, a, key)
			case "retry-after-close":
				u.Message.Text = ""
				u.Message.Closed = []byte("{}")
			}
			m.file = filepath.Join(t.TempDir(), "missing", "cfg.json")
			if err := m.process(c, u); err == nil {
				t.Fatal("missing fault")
			}
			m.file = file
			m.Stop()
			q := New(file, "host", h.b)
			defer q.Stop()
			d := q.active.Load()
			d.api = h.c.api
			if q.state.Offset != 6 {
				t.Fatal("advanced cursor")
			}
			if err := q.process(d, u); err != nil {
				t.Fatal(err)
			}
			if kind == "failed-reselection" {
				k := q.button(a, "resume", action{kind: "open", target: target(h.b.rows[0])}).Data
				h.failSend.Store(true)
				if err := q.process(d, pressed(7, a, k)); err != nil {
					t.Fatal(err)
				}
			}
			for _, ev := range []update{incoming(8, a, "must not submit"), incoming(9, b, "B remains usable")} {
				if err := q.process(d, ev); err != nil {
					t.Fatal(err)
				}
			}
			if len(h.b.jobs) != 1 || h.b.jobs[0].Thread != b {
				t.Fatalf("unexpected old-target delivery: jobs=%d", len(h.b.jobs))
			}
			if kind != "retry-after-close" {
				k := q.button(a, "resume", action{kind: "open", target: target(h.b.rows[0])}).Data
				for _, ev := range []update{pressed(10, a, k), u, incoming(11, a, "resumed after explicit selection")} {
					if err := q.process(d, ev); err != nil {
						t.Fatal(err)
					}
				}
				if len(h.b.jobs) != 2 || h.b.jobs[1].Thread != a {
					t.Fatal("lost explicit selection after stale replay")
				}
			}
		})
	}
}

func TestTelegramOfflineBatchSlowStatus(t *testing.T) {
	h, m, c, j, other := pendingTopics(t)
	a, b := j.Thread, other.Thread
	gate := &sendBarrier{entered: make(chan struct{}), release: make(chan struct{})}
	h.stall.Store(gate)
	u := incoming(10, a, "")
	u.Message.Date -= 305
	u.Message.Closed = []byte("{}")
	h.updates <- []update{incoming(9, b, "/status"), u, incoming(11, b, "after status")}
	done := make(chan error, 1)
	go func() { done <- m.receive(t.Context(), c, 9) }()
	select {
	case <-gate.entered:
	case <-time.After(3 * time.Second):
		close(gate.release)
		t.Fatal("status did not wait")
	}
	admitted := m.TopicCurrent(j)
	unaffected := m.TopicCurrent(other)
	m.mu.Lock()
	cursor, jobs := m.state.Offset, len(h.b.jobs)
	m.mu.Unlock()
	close(gate.release)
	if err := <-done; err != nil {
		t.Fatal(err)
	}
	if cursor != 10 || jobs != 3 || m.state.Offset != 12 || len(h.b.jobs) != 4 || h.b.jobs[3].Thread != b {
		t.Fatal("preflight changed command or cursor ordering")
	}
	after := m.TopicCurrent(j)
	if !unaffected || after {
		t.Fatal("wrong final state")
	}
	if admitted {
		t.Errorf("queued A can start while previously received closure waits on B status delivery")
	}
}

func TestTelegramOfflineBatchClosureRestart(t *testing.T) {
	h, m, c, j, other := pendingTopics(t)
	offset := m.state.Offset
	closed := incoming(offset+1, j.Thread, "")
	closed.Message.Closed = []byte("{}")
	batch := []update{incoming(offset, other.Thread, "before close"), closed}
	file := m.file
	m.file = filepath.Join(t.TempDir(), "missing", "config.json")
	h.updates <- batch
	if err := m.receive(t.Context(), c, offset); err == nil || len(h.b.jobs) != 3 {
		t.Fatal("command ran before its cursor was committed")
	}
	m.file = file
	m.Stop() // Flush the revocation without consuming either update.
	restarted := New(file, "host", h.b)
	defer restarted.Stop()
	d := restarted.active.Load()
	if d == nil || restarted.state.Offset != offset || restarted.state.Threads[j.Thread].ID != "" ||
		restarted.state.Threads[other.Thread] != other.Target {
		t.Fatal("restart lost a pending command, closure, or unrelated topic")
	}
	d.api = h.c.api
	for range 2 {
		h.updates <- batch
		if err := restarted.receive(t.Context(), d, restarted.state.Offset); err != nil {
			t.Fatal(err)
		}
	}
	if len(h.b.jobs) != 4 || h.b.jobs[3].Thread != other.Thread || restarted.state.Offset != offset+2 {
		t.Fatal("redelivery must dispatch only the pending command, once")
	}
}

func TestTelegramOfflineBatchAfterCursorReset(t *testing.T) {
	h, m, c, j, other := pendingTopics(t)
	m.volatile = true
	m.state.LastUpdate = time.Now().Add(-8 * 24 * time.Hour).Unix()
	closed := incoming(2, j.Thread, "")
	closed.Message.Closed = []byte("{}")
	duplicate := incoming(2, other.Thread, "")
	duplicate.Message.Closed = []byte("{}")
	h.updates <- []update{incoming(1, other.Thread, "/status"), closed, duplicate}
	if err := m.receive(t.Context(), c, 0); err != nil {
		t.Fatal(err)
	}
	if m.TopicCurrent(j) || !m.TopicCurrent(other) || m.state.Offset != 3 || m.routingDirty {
		t.Fatal("batch and command cursor disagree after an extended outage")
	}
}
