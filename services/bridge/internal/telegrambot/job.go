package telegrambot

import (
	"fmt"
	"path/filepath"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/messaging"
)

// Job is captured before registration, not when the worker eventually starts.
// A passive subscription never owns (or cancels) a desktop, phone or WeChat run.
type Job struct {
	finished        bool // protected by Manager.mu
	Target          Target
	Grant           *Grant
	RequestID       string
	Thread, Message int64
	created         time.Time
}

func (j *Job) Own() bool { return j != nil && j.RequestID != "" }

// A topic can be closed while a turn waits for a workspace or approval.
// Validate it again before execution without tying an ordinary private
// chat to whichever session the owner may have selected in the meantime.
func (m *Manager) TopicCurrent(j *Job) bool {
	if !j.Own() || j.Thread == 0 {
		return true
	}
	if m == nil || !j.Grant.CanChat() {
		return false
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.state.Settings.Topics && m.state.Threads[j.Thread] == j.Target && j.Grant == m.Capture(j.Target.Dir)
}

// Re-check after acquiring the wire, not only before waiting for it. A late
// queue/progress edit cannot overwrite completion or cross a revoked binding.
func (m *Manager) sendJob(c *connection, j *Job, th, edit int64, text string, k keyboard, final bool) (int64, error) {
	return m.sendTo(c, m.state.Owner, th, edit, text, k, func() bool {
		// A passive job has no originating thread. Its actual destination
		// can still be closed, remapped or unsubscribed while waiting.
		if j.finished != final || th != m.threadOf(j.Target) || j.Grant != m.Capture(j.Target.Dir) {
			return false
		}
		if j.Own() {
			return j.Thread == th
		}
		stamp, ok := m.state.Subscriptions[j.Target.Dir]
		return ok && !stamp.After(j.created)
	})
}
func (m *Manager) Observe(t Target) *Job {
	if g := m.Capture(t.Dir); g != nil {
		return &Job{Target: t, Grant: g, created: time.Now()}
	}
	return nil
}

func (m *Manager) submit(c *connection, th int64, t Target, prompt string, rec *receipt) {
	s, ok := m.resolve(t)
	if !ok || !s.CanChat || !m.permitted(t.Dir, true) {
		m.sendReceiptLocked(c, rec)
		return
	}
	if th > 0 {
		t = target(s)
		if !m.pinThread(th, t) {
			m.sendReceiptLocked(c, rec)
			return
		}
	}
	job := m.Observe(t)
	if job == nil {
		m.sendReceiptLocked(c, rec)
		return
	}
	job.Thread, job.RequestID = th, rec.ID
	header := m.header(s) + "\n#" + short(job.RequestID, 8) + " · "
	id, err := m.send(c, th, 0, header+m.tr("正在提交", "Submitting"), nil)
	if err != nil || !m.live(c) {
		return
	}
	if job.Grant != m.Capture(t.Dir) || m.selected(th) != t || !m.permitted(t.Dir, true) {
		m.sendReceiptLocked(c, rec)
		return
	}
	// A crash from here until the result is saved has an unknown outcome.
	rec.Uncertain = true
	if m.save() != nil {
		rec.Uncertain = false
		m.problem = "storage"
		return
	}
	job.Message = id
	m.remember(id, t)
	queued, err := m.backend.StartTelegram(job, prompt)
	if err != nil {
		rec.Uncertain = false
		if m.save() != nil {
			m.problem = "storage"
		}
		m.sendReceiptLocked(c, rec)
		return
	}
	if queued {
		if _, err = m.sendJob(c, job, th, id, header+m.tr("已排队", "Queued"), nil, false); err != nil {
			return
		}
	}
	m.clearReceiptLocked(c, rec)
}
func (m *Manager) eligibleRoute(j *Job) (int64, bool) {
	if j == nil || j.Grant == nil || j.Grant.owner != m.state.Owner || j.Grant.binding != m.state.Key || j.Grant.device != m.device || j.Grant != m.Capture(j.Target.Dir) {
		return 0, false
	}
	th := m.threadOf(j.Target)
	if j.Own() {
		if j.Thread != th || (m.state.Settings.Topics && th == 0) || !m.permitted(j.Target.Dir, true) {
			return 0, false
		}
	} else if stamp, ok := m.state.Subscriptions[j.Target.Dir]; !ok || stamp.After(j.created) {
		return 0, false
	}
	return th, true
}

func (m *Manager) eligible(j *Job) (messaging.Session, int64, bool) {
	th, ok := m.eligibleRoute(j)
	if !ok {
		return messaging.Session{}, 0, false
	}
	s, ok := m.resolve(j.Target)
	return s, th, ok
}

func (m *Manager) Progress(j *Job, elapsed time.Duration, steps int) {
	if !j.Own() || !m.mu.TryLock() {
		return
	}
	defer m.mu.Unlock()
	if j.finished || !m.state.Settings.Progress || time.Since(m.lastSend) < time.Second {
		return
	}
	s, th, ok := m.eligible(j)
	if !ok {
		return
	}
	m.lastSend = time.Now()
	label := fmt.Sprintf(m.tr("运行中 · %s · %d 次工具调用", "Running · %s · %d tool calls"), elapsed.Round(time.Second), steps)
	m.sendJob(m.active.Load(), j, th, j.Message, m.header(s)+"\n#"+short(j.RequestID, 8)+" · "+label, nil, false)
}

// Notify never forwards prompts, tool traces, approval commands or raw errors.
func (m *Manager) Notify(j *Job, runID, source, outcome, answer string) {
	if j == nil {
		return
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	if j.finished {
		return
	}
	// A terminal result for our own job has a known message to edit.
	// Keep it even if the session catalog is temporarily unavailable.
	if j.Own() && outcome != "approval" {
		if _, ok := m.eligibleRoute(j); ok {
			j.finished = true
			m.notifyResultLocked(j, runID, outcome, answer)
		}
		return
	}
	s, th, ok := m.eligible(j)
	if !ok {
		return
	}
	if outcome != "approval" {
		j.finished = true
	}
	m.deliverLocked(j, runID, source, outcome, answer, s, th, false)
}

func (m *Manager) deliverLocked(j *Job, runID, source, outcome, answer string, s messaging.Session, th int64, retry bool) bool {
	cfg := m.state.Settings
	note := m.tr("执行失败，请在本机查看详情", "Failed. See Studio for details.")
	deliver := cfg.Failure
	switch outcome {
	case "succeeded":
		note = m.tr("✅ 已完成", "✅ Completed")
		deliver = cfg.Success
	case "approval":
		if !cfg.Approval || s.Access != "control" {
			return true
		}
		note = m.tr("⏳ 待审批，请在 Studio 或 Go 处理", "⏳ Approval needed in Studio or Go")
		deliver = true
	case "rejected":
		note = m.tr("审批未通过", "Rejected")
	case "cancelled":
		note = m.tr("已取消", "Cancelled")
	}
	head := m.header(s)
	if cfg.Level == "notify" {
		head = short(m.backend.DeviceName(), 36) + " · " + short(filepath.Base(j.Target.Dir), 36)
	}
	switch source {
	case "telegram":
		source = "Telegram"
	case "weixin":
		source = m.tr("微信", "WeChat")
	case "desktop":
		source = m.tr("电脑端", "desktop")
	case "mobile":
		source = m.tr("手机端", "mobile")
	default:
		source = "Bridge"
	}
	header := fmt.Sprintf("%s\n%s · %s · #%s", head, note, source, short(runID, 8))
	c := m.active.Load()
	if j.Own() {
		header += " · " + short(j.RequestID, 8)
		if !retry && outcome != "approval" && deliver {
			m.sendJob(c, j, th, j.Message, header, nil, true)
			if !m.live(c) || j.Grant != m.Capture(j.Target.Dir) {
				return false
			}
		}
	}
	if !deliver && !j.Own() {
		return true
	}
	var k keyboard
	if cfg.Level != "notify" {
		k = keyboard{{m.button(th, m.tr("返回原会话", "Open session"), action{kind: "open", target: j.Target})}}
		if th != 0 {
			k[0] = append(k[0], button{Text: m.tr("话题", "Topic"), URL: topicURL(m.state.Bot.Username, th)})
		}
	}
	if j.Own() && outcome == "succeeded" && answer != "" {
		body := clean(answer)
		r := []rune(body)
		header += "\n\n" + string(r[:min(len(r), 1400)])
		if len(r) > 1400 {
			k = append(k, []button{m.button(th, m.tr("继续阅读", "Read more"), action{kind: "page", target: j.Target, arg: body, page: 1400})})
		}
	} else if retry && outcome == "succeeded" {
		header += "\n" + m.tr("请打开原会话查看本次结果。", "Open the original session to review the result.")
	}
	if _, _, ok := m.eligible(j); !ok {
		return false
	}
	edit := int64(0)
	if !deliver || retry {
		edit = j.Message
	}
	id, err := m.sendJob(c, j, th, edit, header, k, outcome != "approval")
	if err == nil {
		m.remember(id, j.Target)
	}
	return err == nil
}
