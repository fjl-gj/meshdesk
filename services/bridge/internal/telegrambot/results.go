package telegrambot

import (
	"slices"
	"time"
)

// Result delivery is independent from task execution. The persisted record
// carries no request or answer text. Recovery edits the original, known bot
// message and offers a link back to the same session, never a newer answer.
type resultNotice struct {
	Request, Run, Outcome  string
	Binding, Level         string
	Owner, Thread, Message int64
	Target                 Target
	Expires                int64

	grant  *Grant
	answer string
	busy   bool
}

func (m *Manager) validResult(r *resultNotice) bool {
	if r == nil || r.Request == "" || r.Message <= 0 || r.Owner != m.state.Owner ||
		r.Binding != m.state.Key || r.Level != m.state.Settings.Level || r.Expires < time.Now().Unix() ||
		!slices.Contains(m.state.Settings.Dirs, r.Target.Dir) {
		return false
	}
	g := m.Capture(r.Target.Dir)
	if !g.CanChat() || (r.grant != nil && r.grant != g) {
		return false
	}
	if m.state.Settings.Topics {
		return r.Thread > 0 && m.state.Threads[r.Thread] == r.Target
	}
	return r.Thread == 0
}

func (m *Manager) pruneResultsLocked() {
	m.state.Results = slices.DeleteFunc(m.state.Results, func(r *resultNotice) bool {
		return !m.validResult(r)
	})
}

func (m *Manager) notifyResultLocked(j *Job, runID, outcome, answer string) {
	// A completion supersedes a missed queue acknowledgement.
	m.state.Receipts = slices.DeleteFunc(m.state.Receipts, func(r *receipt) bool { return r != nil && r.ID == j.RequestID })
	r := &resultNotice{
		Request: j.RequestID, Run: runID, Outcome: outcome,
		Binding: j.Grant.binding, Owner: j.Grant.owner, Level: j.Grant.level,
		Target: j.Target, Thread: j.Thread, Message: j.Message, grant: j.Grant,
		Expires: time.Now().Add(7 * 24 * time.Hour).Unix(),
	}
	// Keep a bounded in-memory answer for transient interruptions. Full text
	// stays in the session history and never enters the Telegram state file.
	if outcome == "succeeded" && len(answer) <= 64<<10 {
		r.answer = answer
	}
	m.state.Results = append(m.state.Results, r)
	if m.save() != nil {
		m.problem = "storage"
	}
	m.sendResultLocked(m.active.Load(), r, j, answer, false)
}

func (m *Manager) sendResultLocked(c *connection, r *resultNotice, j *Job, answer string, retry bool) {
	if !m.live(c) || r.busy {
		return
	}
	th, ok := m.eligibleRoute(j)
	if ok && m.validResult(r) && j.Target.ID != "" {
		s, found := m.backend.ResolveSession(j.Target.ID)
		// A missing row is inconclusive. Leave the notice in the rotating
		// outbox until the next pass, revocation, topic closure or expiry.
		if !found {
			return
		}
		if matchesSession(j.Target, s) {
			r.busy = true
			sent := m.deliverLocked(j, r.Run, "telegram", r.Outcome, answer, s, th, retry)
			r.busy = false
			if !m.live(c) || (!sent && m.validResult(r)) {
				return
			}
		}
	}
	m.state.Results = slices.DeleteFunc(m.state.Results, func(n *resultNotice) bool { return n == r })
	if m.save() != nil {
		m.problem = "storage"
	}
}

func (m *Manager) retryResultsLocked(c *connection) {
	if !m.live(c) {
		return
	}
	before := len(m.state.Results)
	m.pruneResultsLocked()
	if len(m.state.Results) != before && m.save() != nil {
		m.problem = "storage"
	}
	// Rotate the batch so a permanently unavailable message cannot starve
	// other topics. The wire lock may release mu while a request is in flight.
	n := min(4, len(m.state.Results))
	batch := slices.Clone(m.state.Results[:n])
	m.state.Results = append(m.state.Results[n:], batch...)
	for _, r := range batch {
		if !m.live(c) || !m.validResult(r) || !slices.Contains(m.state.Results, r) {
			continue
		}
		if r.grant == nil {
			r.grant = m.Capture(r.Target.Dir)
		}
		job := &Job{RequestID: r.Request, Grant: r.grant, Target: r.Target, Thread: r.Thread, Message: r.Message, finished: true}
		m.sendResultLocked(c, r, job, r.answer, true)
	}
}
