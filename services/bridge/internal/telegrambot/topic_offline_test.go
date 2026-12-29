package telegrambot

import (
	"fmt"
	"path/filepath"
	"testing"
	"time"
)

// A switch can expire offline while the next input is still fresh.
func TestTelegramOfflineSwitchFreshnessBoundary(t *testing.T) {
	for _, mode := range []string{"private", "topic", "topic-restart"} {
		topics := mode != "private"
		for _, age := range []int64{295, 305} {
			for _, cmd := range []string{"/new", "切换2"} {
				t.Run(fmt.Sprintf("mode=%s/age=%d/%s", mode, age, cmd), func(t *testing.T) {
					h := paired(t, topics)
					a := h.open(t, 4, h.b.rows[0])
					h.m.mu.Lock()
					h.m.state.Since = time.Now().Unix() - 900
					b := &stopBackend{backend: h.b}
					h.m.backend = b
					b.rows[0].Running, b.rows[0].RunID = true, "existing"
					err := h.m.save()
					h.m.mu.Unlock()
					if err != nil {
						t.Fatal(err)
					}
					m, c := h.m, h.c
					if mode == "topic-restart" {
						m.Stop()
						m = New(m.file, "host", b)
						defer m.Stop()
						c = m.active.Load()
						c.api = h.c.api
					}
					u := incoming(5, a, cmd)
					u.Message.Date -= age
					before := len(h.log())
					if err := m.process(c, u); err != nil {
						t.Fatal(err)
					}
					if age > 300 && (len(h.log()) != before || b.creates != 0) {
						t.Fatal("expired command produced a side effect")
					}
					next := incoming(6, a, "continue the new task")
					next.Message.Date -= 290
					for _, ev := range []update{next, incoming(7, a, "/stop"), incoming(8, a, "/clearqueue")} {
						if err := m.process(c, ev); err != nil {
							t.Fatal(err)
						}
					}
					if len(h.b.jobs) != 0 || len(b.calls) != 0 {
						var target string
						if len(h.b.jobs) > 0 {
							target = h.b.jobs[0].Target.ID
						}
						t.Fatalf("old target received %d job(s) target=%q stops=%v", len(h.b.jobs), target, b.calls)
					}
				})
			}
		}
	}
}

func TestTelegramOfflineSwitchScope(t *testing.T) {
	h := paired(t, true)
	a, b := h.open(t, 4, h.b.rows[0]), h.open(t, 5, h.b.rows[1])
	h.m.mu.Lock()
	h.m.state.Since = time.Now().Unix() - 900
	h.m.mu.Unlock()
	stale := func(id int64, text string) update {
		u := incoming(id, a, text)
		u.Message.Date -= 305
		return u
	}
	other := stale(6, "/new")
	other.Message.Chat.ID++
	other.Message.From.ID++
	forward := stale(7, "/new")
	forward.Message.Forward = []byte("{}")
	previous := stale(8, "/new")
	previous.Message.Date -= 900
	for _, ev := range []update{
		other, forward, previous, stale(9, "/new@DifferentBot"),
		stale(10, "/send /new"), stale(10, "切换2"), incoming(11, a, "still here"),
		stale(12, "/use@FixtureBot 2"),
	} {
		if err := h.m.process(h.c, ev); err != nil {
			t.Fatal(err)
		}
	}
	if len(h.b.jobs) != 1 || h.b.jobs[0].Thread != a {
		t.Fatal("foreign, forwarded, pre-binding, literal or duplicate input disarmed a valid topic")
	}
	h.m.Stop()
	m := New(h.m.file, "host", h.b)
	defer m.Stop()
	c := m.active.Load()
	c.api = h.c.api
	for _, ev := range []update{incoming(13, a, "ignored"), incoming(14, b, "other topic")} {
		if err := m.process(c, ev); err != nil {
			t.Fatal(err)
		}
	}
	if len(h.b.jobs) != 2 || h.b.jobs[1].Thread != b {
		t.Fatal("pause must persist for only the affected topic")
	}
}

func TestTelegramOfflineTopicClosureWithStorageOutage(t *testing.T) {
	h := paired(t, true)
	a := h.open(t, 4, h.b.rows[0])
	b := h.open(t, 5, h.b.rows[1])
	key := h.button(t, a, action{kind: "open", target: target(h.b.rows[0])})
	for i, thread := range []int64{a, a, b} {
		if err := h.m.process(h.c, incoming(int64(6+i), thread, "mock")); err != nil {
			t.Fatal(err)
		}
	}
	if len(h.b.jobs) != 3 {
		t.Fatal("setup")
	}
	queued, unaffected := h.b.jobs[1], h.b.jobs[2]
	u := incoming(9, a, "")
	u.Message.Closed = []byte("{}")
	u.Message.Date -= 305
	h.m.mu.Lock()
	h.m.state.Since = time.Now().Unix() - 900
	old := h.m.file
	h.m.file = filepath.Join(t.TempDir(), "missing", "telegram.json")
	h.m.mu.Unlock()
	err := h.m.process(h.c, u)
	if err == nil {
		t.Fatal("storage fault missing")
	}
	if h.m.TopicCurrent(queued) {
		t.Error("a queued job still passes TopicCurrent after an authenticated closure failed persistence")
	}
	if !h.m.TopicCurrent(unaffected) {
		t.Error("unrelated topic revoked")
	}
	h.m.mu.Lock()
	if _, exists := h.m.actions[key]; exists || h.m.state.Offset != u.ID {
		t.Error("stale button retained or failed cursor consumed")
	}
	h.m.file = old
	h.m.mu.Unlock()
	if err := h.m.process(h.c, u); err != nil {
		t.Fatal(err)
	}
	if h.m.TopicCurrent(queued) || !h.m.TopicCurrent(unaffected) {
		t.Error("control failed after storage recovered")
	}
	h.m.Stop()
	m := New(old, "host", h.b)
	defer m.Stop()
	if m.state.Offset != u.ID+1 || m.state.Threads[a].ID != "" || m.state.Threads[b].ID == "" {
		t.Fatal("retry did not commit closure and cursor together")
	}
}

func TestTelegramOfflineClosureShutdownDuringBackoff(t *testing.T) {
	h := paired(t, true)
	a := h.open(t, 4, h.b.rows[0])
	u := incoming(5, a, "")
	u.Message.Closed = []byte("{}")
	h.m.mu.Lock()
	old := h.m.file
	h.m.file = filepath.Join(t.TempDir(), "missing", "telegram.json")
	h.m.mu.Unlock()
	if h.m.process(h.c, u) == nil {
		t.Fatal("expected failed write")
	}
	h.m.mu.Lock()
	h.m.file = old
	h.m.mu.Unlock()
	// Storage returns before the next poll. A clean shutdown should still
	// flush the revocation without acknowledging the failed update.
	h.m.Stop()
	m := New(old, "host", h.b)
	defer m.Stop()
	if m.state.Threads[a].ID != "" || m.state.Offset != u.ID {
		t.Fatal("restart reactivated closed topic or discarded retry")
	}
	c := m.active.Load()
	c.api = h.c.api
	if err := m.process(c, u); err != nil || m.state.Offset != u.ID+1 {
		t.Fatalf("retry of already removed topic failed: %v", err)
	}
}

func TestTelegramOfflineExpiredActionRestart(t *testing.T) {
	h := paired(t, true)
	a, b := h.open(t, 4, h.b.rows[0]), h.open(t, 5, h.b.rows[1])
	key := h.button(t, a, action{kind: "open", target: target(h.b.rows[1])})
	h.m.mu.Lock()
	v := h.m.actions[key]
	v.expires = time.Now().Add(-time.Minute)
	h.m.actions[key] = v
	h.m.mu.Unlock()
	if err := h.m.process(h.c, pressed(6, a, key)); err != nil {
		t.Fatal(err)
	}
	h.m.Stop()
	m := New(h.m.file, "host", h.b)
	defer m.Stop()
	c := m.active.Load()
	c.api = h.c.api
	for _, ev := range []update{incoming(7, a, "ignored"), incoming(8, b, "ok")} {
		if err := m.process(c, ev); err != nil {
			t.Fatal(err)
		}
	}
	if len(h.b.jobs) != 1 || h.b.jobs[0].Thread != b {
		t.Fatal("unexpected submission")
	}
}
