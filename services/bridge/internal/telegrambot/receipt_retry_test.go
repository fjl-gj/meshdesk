package telegrambot

import (
	"fmt"
	"os"
	"strings"
	"testing"
	"time"
)

func TestTelegramReceiptRetryFairness(t *testing.T) {
	h := paired(t, false)
	h.m.mu.Lock()
	h.m.state.Receipts = []*receipt{{ID: "first", Message: 101}, {ID: "second", Message: 102}}
	h.m.mu.Unlock()
	h.failSend.Store(true)
	h.m.retryReceipts(h.c)
	h.m.mu.Lock()
	queue := h.m.state.Receipts
	h.m.mu.Unlock()
	if len(queue) != 1 || queue[0].ID != "first" || queue[0].RetryAt <= time.Now().Unix() {
		t.Fatal("failed receipt blocked an unrelated one")
	}
	n := len(h.log())
	h.m.retryReceipts(h.c)
	if len(h.log()) != n {
		t.Fatal("retried before the backoff elapsed")
	}
	h.m.mu.Lock()
	queue[0].RetryAt = time.Now().Unix() - 1
	h.m.mu.Unlock()
	h.m.retryReceipts(h.c)
	if len(h.log()) != n+1 || !strings.Contains(h.log()[n].Text, "101") {
		t.Fatal("receipt was dropped after a temporary error")
	}
}

func fullOutbox(t *testing.T) *harness {
	t.Helper()
	h := paired(t, false)
	h.open(t, 4, h.b.rows[0])
	h.m.mu.Lock()
	for i := 1; i <= maxReceipts; i++ {
		h.m.state.Receipts = append(h.m.state.Receipts, &receipt{ID: fmt.Sprint(i), Message: int64(i), Uncertain: true})
	}
	h.m.mu.Unlock()
	return h
}

func TestTelegramReceiptOverflow(t *testing.T) {
	h := fullOutbox(t)
	n := len(h.log())
	if err := h.m.process(h.c, incoming(10, 0, "fixture")); err != nil {
		t.Fatal("overflow stalled the update cursor", err)
	}
	if len(h.log()) != n+1 || !strings.Contains(h.log()[n].Text, "Not started") || len(h.b.jobs) != 0 {
		t.Fatal("overflow must tell the sender that nothing was started")
	}
	if err := h.m.process(h.c, incoming(10, 0, "fixture")); err != nil || len(h.log()) != n+1 {
		t.Fatal("overflow replayed delivery")
	}
	if err := h.m.process(h.c, incoming(11, 0, "/menu")); err != nil || len(h.log()) <= n+1 {
		t.Fatal("overflow blocked the next update")
	}
}

func TestTelegramReceiptOverflowOfflineAndRestart(t *testing.T) {
	h := fullOutbox(t)
	h.offline.Store(true)
	for _, id := range []int64{10, 11, 11} {
		if err := h.m.process(h.c, incoming(id, 0, "sensitive fixture prompt")); err != nil {
			t.Fatal(err)
		}
	}
	h.m.Stop()
	raw, err := os.ReadFile(h.m.file)
	if err != nil || strings.Contains(string(raw), "sensitive fixture prompt") {
		t.Fatal("unexpected persisted data")
	}
	m := New(h.m.file, "host", h.b)
	defer m.Stop()
	c := m.active.Load()
	if c == nil || m.state.Offset != 12 || len(m.state.Receipts) != maxReceipts || m.state.Overflow == nil || *m.state.Overflow != (receiptOverflow{Count: 2, LastMessage: 11}) {
		t.Fatal("rejection summary and cursor were not committed together")
	}
	c.api = h.c.api
	h.offline.Store(false)
	n := len(h.log())
	m.retryReceipts(c)
	m.retryReceipts(c)
	notices := 0
	for _, msg := range h.log()[n:] {
		if strings.Contains(msg.Text, "Not started: 2") && strings.Contains(msg.Text, "#11") {
			notices++
		}
	}
	if notices != 1 || len(h.b.jobs) != 0 || m.state.Overflow != nil || len(m.state.Receipts) != maxReceipts-8 {
		t.Fatal("lost or replayed rejection after recovery")
	}
}
