package telegrambot

import (
	"path/filepath"
	"testing"
	"time"
)

func TestTelegramOfflineCloseDuringNotification(t *testing.T) {
	for _, mode := range []string{"own", "passive", "passive-other", "passive-invalid"} {
		t.Run(mode, func(t *testing.T) {
			h, m, c, j, b := pendingTopics(t)
			closeID := j.Thread
			if mode != "own" {
				m.state.Subscriptions = map[string]time.Time{j.Target.Dir: time.Now().Add(-time.Hour)}
				j = m.Observe(j.Target)
			}
			if mode == "passive-other" {
				closeID = b.Thread
			}
			prior := len(h.log())
			c.wire.Lock()
			locked := true
			defer func() {
				if locked {
					c.wire.Unlock()
				}
			}()
			done := make(chan struct{})
			go func() { defer close(done); m.Notify(j, "task", "desktop", "succeeded", "test answer") }()
			waitFor(t, func() bool { m.mu.Lock(); defer m.mu.Unlock(); return j.finished })
			u := incoming(m.state.Offset, closeID, "")
			u.Message.Closed = []byte("{}")
			if mode == "passive-invalid" {
				u.Message.From.ID++
			}
			h.updates <- []update{u}
			if err := m.receive(t.Context(), c, m.state.Offset); err != nil {
				t.Fatal(err)
			}
			c.wire.Unlock()
			locked = false
			<-done
			sent := h.log()[prior:]
			closed := m.state.Threads[closeID].ID == ""
			if closed != (mode != "passive-invalid") {
				t.Fatal("unexpected closure state")
			}
			if mode == "passive-other" || mode == "passive-invalid" {
				if len(sent) != 1 || sent[0].Thread != m.threadOf(j.Target) {
					t.Error("unrelated notice lost or misrouted")
				}
			} else if len(sent) != 0 {
				t.Error("attempted delivery after closure")
			}
		})
	}
}
func TestTelegramOfflineCloseOrdersOpenCallbacks(t *testing.T) {
	for _, mode := range []string{"open-A-before-close", "open-A-after-close", "open-B-before-close", "open-A-only", "replay", "foreign-close", "reopen"} {
		t.Run(mode, func(t *testing.T) {
			h, m, c, j, b := pendingTopics(t)
			tt := j.Target
			if mode == "open-B-before-close" {
				tt = b.Target
			}
			key := m.button(0, "open", action{kind: "open", target: tt}).Data
			id := m.state.Offset
			click := pressed(id, 0, key)
			u := incoming(id+1, j.Thread, "")
			u.Message.Closed = []byte("{}")
			events := []update{click, u}
			switch mode {
			case "open-A-after-close":
				u.ID = id
				click.ID = id + 1
				events = []update{u, click}
			case "open-A-only":
				events = []update{click}
			case "foreign-close":
				u.Message.From.ID++
			case "replay":
				file := m.file
				m.file = filepath.Join(t.TempDir(), "missing", "state")
				h.updates <- events
				if err := m.receive(t.Context(), c, id); err == nil || m.state.Offset != id || m.TopicCurrent(j) {
					t.Fatal("closure not enforced before cursor save failure")
				}
				m.file = file
			case "reopen":
				next := m.button(0, "open", action{kind: "open", target: tt}).Data
				events = append(events, pressed(id+2, 0, next))
			}
			h.updates <- events
			if err := m.receive(t.Context(), c, id); err != nil {
				t.Fatal(err)
			}
			newA := m.threadOf(j.Target)
			if !m.TopicCurrent(b) {
				t.Fatal("B lost")
			}
			switch mode {
			case "open-A-only", "foreign-close":
				if newA != j.Thread || !m.TopicCurrent(j) {
					t.Fatal("valid A mapping lost")
				}
			case "open-A-after-close", "reopen":
				if newA == 0 || newA == j.Thread || m.TopicCurrent(j) {
					t.Fatal("later explicit open did not create an independent topic")
				}
			default:
				if newA != 0 || m.TopicCurrent(j) {
					t.Error("earlier open recreated A despite subsequent close")
				}
			}
		})
	}
}
