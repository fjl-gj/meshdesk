package telegrambot

import "fmt"

// This is a receipt outbox, never a command queue. Store neither prompt
// text nor a reusable target. A retry can only deliver an outcome notice.
type receipt struct {
	ID              string
	Thread, Message int64
	Uncertain       bool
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
	if _, err := m.send(c, th, 0, label, nil); err != nil {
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
	// Bound retries per successful poll. A failed notification must not
	// replay the original task or delay a newer command indefinitely.
	for _, r := range append([]*receipt(nil), m.state.Receipts[:min(4, len(m.state.Receipts))]...) {
		if !m.sendReceiptLocked(c, r) {
			break
		}
	}
	m.retryResultsLocked(c)
}
