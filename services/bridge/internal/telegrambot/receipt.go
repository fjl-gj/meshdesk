package telegrambot

import (
	"fmt"
	"slices"
	"time"
)

const maxReceipts = 64

// This is a receipt outbox, never a command queue. Store neither prompt
// text nor a reusable target. A retry can only deliver an outcome notice.
type receipt struct {
	ID              string
	Thread, Message int64
	Uncertain       bool
	RetryAt         int64 `json:",omitempty"`
	Attempts        uint8 `json:",omitempty"`
}

// Keep a bounded, owner-only summary even if the network is down for
// many updates. This must never include prompt, thread or session data.
type receiptOverflow struct {
	Count, LastMessage int64
}

func (m *Manager) sendOverflowLocked(c *connection) {
	r := m.state.Overflow
	if !m.live(c) || m.state.Owner == 0 || r == nil {
		return
	}
	text := fmt.Sprintf(m.tr("回执积压，%d 条消息未启动（最近一条 #%d）。请在 Studio 核对后手动重发。", "Receipt backlog. Not started: %d messages (latest #%d). Check Studio before resending."), r.Count, r.LastMessage)
	if _, err := m.send(c, 0, 0, text, nil); err != nil || m.state.Overflow != r {
		return
	}
	m.state.Overflow = nil
	if m.save() != nil {
		m.problem = "storage"
	}
}

func (m *Manager) clearReceiptLocked(c *connection, r *receipt) {
	if !m.live(c) {
		return
	}
	for i, v := range m.state.Receipts {
		if v != r {
			continue
		}
		m.state.Receipts = append(m.state.Receipts[:i], m.state.Receipts[i+1:]...)
		if m.save() != nil {
			m.problem = "storage"
		}
		return
	}
}

func (m *Manager) sendReceiptLocked(c *connection, r *receipt) bool {
	if !m.live(c) || m.state.Owner == 0 || r == nil {
		return false
	}
	text := m.tr("未启动，请核对会话和权限后重新发送。", "Not started. Check the session and permissions before resending.")
	if r.Uncertain {
		text = m.tr("执行状态未确认，请先在 Studio 核对，不要重复发送。", "Execution unconfirmed. Check Studio before resending.")
	}
	label := fmt.Sprintf("#%s · %s %d\n%s", short(r.ID, 8), m.tr("消息", "Message"), r.Message, text)
	th := r.Thread
	if th != 0 && m.state.Threads[th].ID == "" {
		th = 0
	}
	// A terminal result may have superseded this notice while waiting for
	// the connection's wire lock.
	if _, err := m.sendTo(c, m.state.Owner, th, 0, label, nil, func() bool {
		return slices.Contains(m.state.Receipts, r)
	}); err != nil {
		return false
	}
	m.clearReceiptLocked(c, r)
	return true
}

func (m *Manager) retryReceipts(c *connection) {
	c.route.Lock()
	defer c.route.Unlock()
	m.mu.Lock()
	defer m.mu.Unlock()
	if !m.live(c) {
		return
	}
	m.sendOverflowLocked(c)
	// Rotate failures behind pending notices and back off individually.
	// Sending releases mu, so only attempt notices still in the outbox.
	dirty := false
	budget := 4
	for _, r := range slices.Clone(m.state.Receipts) {
		if !m.live(c) || budget == 0 {
			break
		}
		if r == nil || r.RetryAt > time.Now().Unix() || !slices.Contains(m.state.Receipts, r) {
			continue
		}
		budget--
		if m.sendReceiptLocked(c, r) || !m.live(c) {
			continue
		}
		queue := m.state.Receipts
		if i := slices.Index(queue, r); i >= 0 {
			copy(queue[i:], queue[i+1:])
			queue[len(queue)-1] = r
			delay := min(300, 5<<min(6, r.Attempts))
			r.RetryAt = time.Now().Unix() + int64(delay)
			if r.Attempts < 6 {
				r.Attempts++
			}
			dirty = true
		}
	}
	if dirty && m.live(c) && m.save() != nil {
		m.problem = "storage"
	}
	m.retryResultsLocked(c)
}
