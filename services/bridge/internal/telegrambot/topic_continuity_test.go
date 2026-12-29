package telegrambot

import (
	"testing"
	"time"
)

func TestTelegramDelayedClose(t *testing.T) {
	h := paired(t, true)
	th := h.open(t, 4, h.b.rows[0])
	if err := h.m.process(h.c, incoming(5, th, "fixture")); err != nil {
		t.Fatal(err)
	}
	j := h.b.jobs[0]
	delayed := incoming(6, th, "")
	delayed.Message.Closed = []byte("{}")
	delayed.Message.Date -= 305
	h.m.mu.Lock()
	h.m.state.Since = time.Now().Unix() - 900
	h.m.mu.Unlock()
	if err := h.m.process(h.c, delayed); err != nil {
		t.Fatal(err)
	}
	if h.m.TopicCurrent(j) {
		t.Errorf("close older than 5m: prior job still current, offset=%d", h.m.state.Offset)
	}
	now := incoming(7, th, "")
	now.Message.Closed = []byte("{}")
	if err := h.m.process(h.c, now); err != nil {
		t.Fatal(err)
	}
	if h.m.TopicCurrent(j) {
		t.Fatal("control: failed to close current topic")
	}
}

func TestTelegramOfflineUpdatesRespectOwnerBindingAndCursor(t *testing.T) {
	h := paired(t, true)
	th := h.open(t, 4, h.b.rows[0])
	h.m.mu.Lock()
	h.m.state.Since = time.Now().Unix() - 900
	h.m.mu.Unlock()
	closeTopic := func(id int64, age int64) update {
		u := incoming(id, th, "")
		u.Message.Date -= age
		u.Message.Closed = []byte("{}")
		return u
	}
	wrong := closeTopic(5, 305)
	wrong.Message.From.ID++
	wrong.Message.Chat.ID++
	stale := incoming(7, th, "do not replay")
	stale.Message.Date -= 305
	for _, event := range []update{wrong, closeTopic(6, 1800), stale, closeTopic(6, 305)} {
		if err := h.m.process(h.c, event); err != nil {
			t.Fatal(err)
		}
	}
	if len(h.b.jobs) != 0 {
		t.Fatal("offline text executed")
	}
	if err := h.m.process(h.c, incoming(8, th, "still current")); err != nil {
		t.Fatal(err)
	}
	if len(h.b.jobs) != 1 || h.b.jobs[0].Thread != th {
		t.Fatal("invalid or replayed closure removed current topic")
	}
}

func TestTelegramInterruptedSelection(t *testing.T) {
	h := paired(t, true)
	a := h.open(t, 4, h.b.rows[0])
	key := h.button(t, a, action{kind: "open", target: target(h.b.rows[1])})
	h.c.wire.Lock()
	locked := true
	defer func() {
		if locked {
			h.c.wire.Unlock()
		}
	}()
	done := make(chan error, 1)
	go func() { done <- h.m.process(h.c, pressed(5, a, key)) }()
	waitFor(t, func() bool { h.m.mu.Lock(); defer h.m.mu.Unlock(); _, ok := h.m.actions[key]; return !ok })
	st := h.m.Status()
	cfg := st.Settings
	cfg.Progress = !cfg.Progress
	if err := h.m.Configure(st.Revision, cfg, false); err != nil {
		t.Fatal(err)
	}
	h.c.wire.Unlock()
	locked = false
	if err := <-done; err != nil {
		t.Fatal(err)
	}
	if err := h.m.process(h.c, incoming(6, a, "fixture")); err != nil {
		t.Fatal(err)
	}
	if len(h.b.jobs) != 0 {
		t.Errorf("selection interrupted by unrelated progress setting: task submitted to %q", h.b.jobs[0].Target.ID)
	}
}

func TestTelegramRestartWhilePaused(t *testing.T) {
	h := paired(t, true)
	a := h.open(t, 4, h.b.rows[0])
	key := h.button(t, a, action{kind: "open", target: target(h.b.rows[1])})
	h.failSend.Store(true)
	if err := h.m.process(h.c, pressed(5, a, key)); err != nil {
		t.Fatal(err)
	}
	if err := h.m.process(h.c, incoming(6, a, "fixture")); err != nil {
		t.Fatal(err)
	}
	if len(h.b.jobs) != 0 {
		t.Fatal("failed switch did not pause input")
	}
	h.m.Stop()
	m := New(h.m.file, "host", h.b)
	defer m.Stop()
	c := m.active.Load()
	c.api = h.c.api
	if err := m.process(c, incoming(7, a, "fixture")); err != nil {
		t.Fatal(err)
	}
	if len(h.b.jobs) != 0 {
		t.Errorf("failed switch after restart: task submitted to %q without selection", h.b.jobs[0].Target.ID)
	}
	// An explicit re-selection must also survive a second restart.
	m.mu.Lock()
	key = m.button(a, "resume", action{kind: "open", target: target(h.b.rows[0])}).Data
	m.mu.Unlock()
	if err := m.process(c, pressed(8, a, key)); err != nil {
		t.Fatal(err)
	}
	m.Stop()
	reopened := New(h.m.file, "host", h.b)
	defer reopened.Stop()
	conn := reopened.active.Load()
	conn.api = h.c.api
	if err := reopened.process(conn, incoming(9, a, "resumed")); err != nil {
		t.Fatal(err)
	}
	if len(h.b.jobs) != 1 || h.b.jobs[0].Thread != a {
		t.Fatal("re-selection did not restore input")
	}
}

func TestTelegramReceiptMultiBatch(t *testing.T) {
	h := paired(t, false)
	h.m.mu.Lock()
	for i := int64(1); i <= 12; i++ {
		h.m.state.Receipts = append(h.m.state.Receipts, &receipt{ID: number(i), Message: i})
	}
	h.m.mu.Unlock()
	h.offline.Store(true)
	h.m.retryReceipts(h.c)
	h.offline.Store(false)
	h.m.retryReceipts(h.c)
	h.m.retryReceipts(h.c)
	h.m.mu.Lock()
	defer h.m.mu.Unlock()
	if len(h.m.state.Receipts) != 4 {
		t.Fatal("healthy receipts still blocked")
	}
	for _, r := range h.m.state.Receipts {
		if r.Message > 4 {
			t.Fatal("wrong receipt retained")
		}
	}
}
