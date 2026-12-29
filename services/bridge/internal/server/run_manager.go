package server

import (
	"context"
	"fmt"
	"strings"
	"sync"
	"time"

	"github.com/google/uuid"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/discovery"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/telegrambot"
)

// Retain terminal metadata only, to reconcile a missed event after reconnect.
type turnResult struct {
	provider, dir, origin string
	alias                 string
	SessionID             string `json:"sessionId"`
	RemoteID              string `json:"remoteSessionId,omitempty"`
	RunID                 string `json:"runId"`
	Outcome               string `json:"outcome"`
	cursor                int64
}

// The public ID can be reused after an external workspace move. A task
// belongs only to the project and provider through which it was started.
func sameTurnScope(provider, dir, origin, otherProvider, otherDir, otherOrigin string) bool {
	return provider == otherProvider && pathKey(dir) == pathKey(otherDir) &&
		(origin == otherOrigin || (provider != "antigravity" && (origin == "" || otherOrigin == "")))
}

func (r *detachedRun) matchesRow(row discovery.SessionSummary) bool {
	return r != nil && sameTurnScope(r.provider, r.dir, r.origin, row.ProviderID, row.Workdir, row.OriginForm)
}

func (t turnResult) matchesRow(row discovery.SessionSummary) bool {
	return sameTurnScope(t.provider, t.dir, t.origin, row.ProviderID, row.Workdir, row.OriginForm)
}

type detachedRun struct {
	device                string
	tg                    *telegrambot.Job
	dir, provider, source string
	origin                string
	bindFailed            bool // protected by s.mu
	pauseQueue            bool // protected by s.mu; previous turn outcome is uncertain
	stopRequested         bool // protected by s.mu
	revoked               bool // protected by s.mu
	writerBlocked         bool // run goroutine only
	writerDone            <-chan struct{}
	required              accessLevel
	started               time.Time
	binding, notify       context.Context
	answer                string
	// assigned under s.mu after a newly created session gets a native ID
	nativeID string

	runID    string
	outcome  string
	id       string
	remoteID string
	prompt   string
	cancel   context.CancelFunc

	mu       sync.Mutex
	events   []provider.StreamEvent
	subs     map[chan provider.StreamEvent]*runReader
	seq      uint64
	finished bool
}

func newDetachedRun(id, remoteID, prompt string, cancel context.CancelFunc) *detachedRun {
	r := &detachedRun{
		runID: uuid.NewString(), started: time.Now(), nativeID: remoteID,
		id:       id,
		remoteID: remoteID,
		prompt:   prompt,
		cancel:   cancel,
		subs:     make(map[chan provider.StreamEvent]*runReader),
	}
	if prompt != "" {
		r.seq++
		r.events = append(r.events, provider.StreamEvent{Type: "user_prompt", Text: prompt, Seq: r.seq, RunID: r.runID})
	}
	return r
}

func (r *detachedRun) publish(evt provider.StreamEvent) {
	r.mu.Lock()
	if r.finished {
		r.mu.Unlock()
		return
	}
	r.seq++
	evt.Seq, evt.RunID = r.seq, r.runID
	// Coalesce text first. If a long tool-heavy run fills the replay
	// buffer, summarize older progress while retaining the full answer,
	// the initial prompt, and a contiguous sequence range.
	n := len(r.events)
	if n > 0 && (evt.Type == "delta" || evt.Type == "thought") && r.events[n-1].Type == evt.Type {
		last := &r.events[n-1]
		if evt.Type == "delta" || len(last.Text) < 16*1024 {
			last.Text += evt.Text
		}
		last.Through = evt.Seq
	} else {
		if n >= 256 {
			first := 0
			if r.events[0].Type == "user_prompt" {
				first = 1
			}
			part := r.events[first:128]
			var answer strings.Builder
			for _, e := range part {
				if e.Type == "delta" || e.Type == "text" {
					answer.WriteString(e.Text)
				}
			}
			tail := part[len(part)-1]
			summary := provider.StreamEvent{Type: "delta", Text: answer.String(), Seq: part[0].Seq, Through: max(tail.Through, tail.Seq), RunID: r.runID}
			if answer.Len() == 0 {
				summary.Type = "status"
				summary.Text = "正在同步执行进度"
			}
			r.events[first] = summary
			r.events = append(r.events[:first+1], r.events[128:]...)
		}
		r.events = append(r.events, evt)
	}
	for _, reader := range r.subs {
		reader.push(evt, false)
	}
	r.mu.Unlock()
}

func (r *detachedRun) finish(finalEvt provider.StreamEvent) {
	r.mu.Lock()
	if r.finished {
		r.mu.Unlock()
		return
	}
	if finalEvt.Outcome == "" {
		finalEvt.Outcome = "failed"
		if finalEvt.Type == "done" {
			finalEvt.Outcome = "succeeded"
		}
	}
	r.seq++
	finalEvt.Seq = r.seq
	finalEvt.RunID = r.runID
	r.outcome = finalEvt.Outcome
	r.events = append(r.events, finalEvt)
	r.finished = true
	for _, reader := range r.subs {
		reader.push(finalEvt, true)
	}
	r.mu.Unlock()
}

func (r *detachedRun) subscribe() (replay []provider.StreamEvent, ch chan provider.StreamEvent, done bool) {
	r.mu.Lock()
	defer r.mu.Unlock()
	replay = append([]provider.StreamEvent(nil), r.events...)
	if r.finished {
		return replay, nil, true
	}
	ch = make(chan provider.StreamEvent, 64)
	r.subs[ch] = &runReader{ch: ch, stop: make(chan struct{})}
	return replay, ch, false
}

func (r *detachedRun) unsubscribe(ch chan provider.StreamEvent) {
	if ch == nil {
		return
	}
	r.mu.Lock()
	if reader := r.subs[ch]; reader != nil {
		close(reader.stop)
		delete(r.subs, ch)
	}
	r.mu.Unlock()
}

func (s *Server) registerRun(run *detachedRun) {
	s.mu.Lock()
	if s.runs == nil {
		s.runs = make(map[string]*detachedRun)
	}
	if run.id != "" {
		s.runs[run.id] = run
	}
	if run.remoteID != "" {
		s.runs[run.remoteID] = run
	}
	s.mu.Unlock()
	s.emitHubEvent(HubEvent{
		Type:      "session_started",
		RunID:     run.runID,
		SessionID: run.id,
		Running:   true,
	})
}

func (s *Server) unregisterRun(run *detachedRun) {
	run.mu.Lock()
	outcome := run.outcome
	run.mu.Unlock()
	s.mu.Lock()
	if outcome != "" {
		if len(s.recentRuns) >= eventHistoryLimit {
			s.recentRuns = s.recentRuns[1:]
		}
		// The cursor is host-local. Even rapid turns sharing a clock tick
		// must have distinct positions in the completion log.
		cursor := time.Now().UnixMicro()
		if n := len(s.recentRuns); n > 0 && cursor <= s.recentRuns[n-1].cursor {
			cursor = s.recentRuns[n-1].cursor + 1
		}
		s.recentRuns = append(s.recentRuns, turnResult{
			provider: run.provider, dir: run.dir, origin: run.origin,
			SessionID: run.id, RemoteID: run.nativeID, alias: run.remoteID, RunID: run.runID, Outcome: outcome, cursor: cursor,
		})
	}
	s.sessionsAt = time.Time{}
	if s.runs[run.id] == run {
		delete(s.runs, run.id)
	}
	if run.remoteID != "" && s.runs[run.remoteID] == run {
		delete(s.runs, run.remoteID)
	}
	if (run.bindFailed || run.pauseQueue) && len(s.queues[run.id]) > 0 {
		if s.interrupted == nil {
			s.interrupted = make(map[string][]QueuedTurn)
		}
		for _, item := range s.queues[run.id] {
			item.Interrupted = true
			item.tg, item.binding, item.notify = nil, nil, nil
			s.interrupted[run.id] = append(s.interrupted[run.id], item)
		}
		delete(s.queues, run.id)
	}
	s.saveQueueLocked()
	s.mu.Unlock()
	s.emitHubEvent(HubEvent{
		Type:      "session_finished",
		RunID:     run.runID,
		Outcome:   outcome,
		SessionID: run.id,
		Running:   false,
	})
}

// A different session can be writing the same checkout. Join the list before
// waiting so later writers cannot overtake us. Reads and independent projects
// remain concurrent. No server lock is held while a provider or Git runs.
func (s *Server) acquireWriter(ctx context.Context, run *detachedRun) (func(), bool) {
	s.mu.Lock()
	if s.writers == nil {
		s.writers = make(map[*detachedRun]chan struct{})
	}
	var earlier []chan struct{}
	for other, done := range s.writers {
		if overlapsWorkspace(other.dir, run.dir) {
			earlier = append(earlier, done)
		}
	}
	done := make(chan struct{})
	s.writers[run] = done
	s.mu.Unlock()
	release := func() {
		s.mu.Lock()
		delete(s.writers, run)
		close(done)
		s.mu.Unlock()
	}
	if len(earlier) > 0 {
		run.publish(provider.StreamEvent{Type: "status", Text: "正在等待同一工作区的任务完成"})
	}
	for _, prior := range earlier {
		select {
		case <-prior:
		case <-ctx.Done():
			release()
			return nil, false
		}
	}
	return release, true
}

func (s *Server) getRun(id, remoteID string) *detachedRun {
	s.mu.RLock()
	defer s.mu.RUnlock()
	if run, ok := s.runs[id]; ok {
		return run
	}
	if remoteID != "" {
		if run, ok := s.runs[remoteID]; ok {
			return run
		}
	}
	return nil
}

// tryRegisterRunOrEnqueue atomically checks whether a session already has an
// active run. If idle, it registers run and emits session_started. If busy and
// qItem is non-nil, it appends qItem to the server queue under the same lock
// and emits queue_changed, eliminating TOCTOU races across mobile/desktop.
func (s *Server) tryRegisterRunOrEnqueue(run *detachedRun, qItem *QueuedTurn, policyEpoch ...uint64) (registered bool, queueSnap []QueuedTurn) {
	mirror := s.mirrorAlias(run.remoteID)
	s.mu.Lock()
	if s.mirrorBusyLocked(mirror) || s.gatewayBusyLocked(run.remoteID) || s.restoringLocked(run.dir) || (len(policyEpoch) > 0 && s.policyEpoch != policyEpoch[0]) || (run.binding != nil && run.binding.Err() != nil) {
		s.mu.Unlock()
		return false, nil
	}
	active := s.runs[run.id]
	if active == nil && run.remoteID != "" {
		active = s.runs[run.remoteID]
	}
	if active != nil {
		if !sameTurnScope(active.provider, active.dir, active.origin, run.provider, run.dir, run.origin) {
			s.mu.Unlock()
			return false, nil
		}
		run.id = active.id
	}
	if q := s.queues[run.id]; len(q) > 0 && q[0].provider != "" &&
		!sameTurnScope(q[0].provider, q[0].dir, q[0].origin, run.provider, run.dir, run.origin) {
		s.mu.Unlock()
		return false, nil
	}
	busy := active != nil || len(s.queues[run.id]) > 0
	if busy {
		if qItem != nil {
			item := *qItem
			if item.ID == "" {
				item.ID = fmt.Sprintf("sq_%d_%d", time.Now().UnixMilli(), queueSeq.Add(1))
			}
			if item.CreatedAt.IsZero() {
				item.CreatedAt = time.Now()
			}
			if s.queues == nil {
				s.queues = make(map[string][]QueuedTurn)
			}
			old := s.queues[run.id]
			s.queues[run.id] = append(old, item)
			if !s.saveQueueLocked() {
				s.queues[run.id] = old
				s.mu.Unlock()
				return false, nil
			}
			queueSnap = append([]QueuedTurn(nil), s.queues[run.id]...)
			s.mu.Unlock()
			s.emitHubEvent(HubEvent{
				Type:       "queue_changed",
				SessionID:  run.id,
				QueueCount: len(queueSnap),
				Source:     item.Source,
			})
			return false, queueSnap
		}
		s.mu.Unlock()
		return false, nil
	}
	if s.runs == nil {
		s.runs = make(map[string]*detachedRun)
	}
	if run.id != "" {
		s.runs[run.id] = run
	}
	if run.remoteID != "" {
		s.runs[run.remoteID] = run
	}
	if !s.saveQueueLocked() {
		delete(s.runs, run.id)
		delete(s.runs, run.remoteID)
		s.mu.Unlock()
		return false, nil
	}
	s.mu.Unlock()
	s.emitHubEvent(HubEvent{
		Type:      "session_started",
		RunID:     run.runID,
		SessionID: run.id,
		Running:   true,
	})
	return true, nil
}

// tryPopQueueAndRegisterRun atomically verifies the session is idle, pops the
// next queued turn, and registers its detachedRun in one critical section.
func (s *Server) tryPopQueueAndRegisterRun(
	id, remoteID string,
	makeRun func(QueuedTurn) *detachedRun,
	checks ...func(QueuedTurn) bool,
) (*detachedRun, QueuedTurn, bool) {
	mirror := s.mirrorAlias(remoteID)
	s.mu.Lock()
	if s.runs[id] != nil || (remoteID != "" && s.runs[remoteID] != nil) || s.gatewayBusyLocked(remoteID) || s.mirrorBusyLocked(mirror) {
		s.mu.Unlock()
		return nil, QueuedTurn{}, false
	}
	q := s.queues[id]
	if len(q) == 0 {
		s.mu.Unlock()
		return nil, QueuedTurn{}, false
	}
	head := q[0]
	for _, check := range checks {
		if !check(head) {
			s.mu.Unlock()
			return nil, QueuedTurn{}, false
		}
	}
	remCount := len(q) - 1
	if len(q) == 1 {
		delete(s.queues, id)
	} else {
		s.queues[id] = append([]QueuedTurn(nil), q[1:]...)
	}
	run := makeRun(head)
	if s.runs == nil {
		s.runs = make(map[string]*detachedRun)
	}
	if run.id != "" {
		s.runs[run.id] = run
	}
	if run.remoteID != "" {
		s.runs[run.remoteID] = run
	}
	if !s.saveQueueLocked() {
		delete(s.runs, run.id)
		delete(s.runs, run.remoteID)
		s.queues[id] = q
		if run.cancel != nil {
			run.cancel()
		}
		s.mu.Unlock()
		return nil, QueuedTurn{}, false
	}
	s.mu.Unlock()
	s.emitHubEvent(HubEvent{
		Type:       "queue_changed",
		SessionID:  id,
		QueueCount: remCount,
		Source:     head.Source,
	})
	s.emitHubEvent(HubEvent{
		Type:      "session_started",
		RunID:     run.runID,
		SessionID: run.id,
		Running:   true,
	})
	return run, head, true
}

// Native IDs are only aliases within their provider and working directory.
func runAlias(provider, dir, remote string, origin ...string) string {
	if remote == "" || provider == "" {
		return remote
	}
	if provider == "antigravity" && len(origin) > 0 {
		provider += "\x00" + origin[0]
	}
	return provider + "\x00" + pathKey(dir) + "\x00" + remote
}

// Keep the ordinary, project-qualified alias for subscriptions, queue
// ownership and cancellation. Exclusion must survive an index move: one
// native thread can have a new project while the previous run is still live.
type nativeExclusion struct {
	alias, origin, raw, mirror string
}

func antigravityAlias(alias string) (origin, raw string) {
	rest, ok := strings.CutPrefix(alias, "antigravity\x00")
	if !ok {
		return "", ""
	}
	origin, rest, _ = strings.Cut(rest, "\x00")
	_, raw, _ = strings.Cut(rest, "\x00")
	return origin, raw
}

// Resolve the physical peer before taking s.mu. Same-name independent
// roots must still be allowed to execute concurrently.
func (s *Server) mirrorAlias(alias string) nativeExclusion {
	origin, raw := antigravityAlias(alias)
	return nativeExclusion{alias, origin, raw, discovery.AntigravityMirrorOrigin(s.brainDir, origin, raw)}
}

func (e nativeExclusion) conflicts(alias string) bool {
	if e.raw == "" || e.alias == alias {
		return false // exact matches use the ordinary same-session path
	}
	origin, raw := antigravityAlias(alias)
	return raw == e.raw && (origin == e.origin || (e.mirror != "" && origin == e.mirror))
}

func (s *Server) mirrorBusyLocked(exclusion nativeExclusion) bool {
	if exclusion.raw == "" {
		return false
	}
	for alias := range s.runs {
		if exclusion.conflicts(alias) {
			return true
		}
	}
	for run := range s.gwTurns {
		if exclusion.conflicts(run.remoteID) {
			return true
		}
	}
	return false
}

func (s *Server) bindNativeRun(run *detachedRun, raw string) error {
	if raw == "" {
		return nil
	}
	alias := runAlias(run.provider, run.dir, raw, run.origin)
	mirror := s.mirrorAlias(alias)
	s.sessionGate.Lock()
	defer s.sessionGate.Unlock()
	// A provider can report a previously issued ID on session creation.
	// Check the native project before writing a first association.
	foreign := false
	if run.provider == "antigravity" {
		foreign = !s.matchesAntigravityProject(run.origin, raw, run.dir, true)
	} else if run.remoteID == "" && s.store != nil {
		if key := nativeID(run.provider, raw, run.origin); key != "" {
			if local, ok := s.readSession(key); ok && local.Workdir != "" {
				foreign = pathKey(canonicalDir(local.Workdir)) != pathKey(canonicalDir(run.dir))
			}
		}
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if foreign || run.bindFailed || s.gatewayBusyLocked(alias) || s.mirrorBusyLocked(mirror) || s.runs[run.id] != run || (s.runs[alias] != nil && s.runs[alias] != run) ||
		(run.remoteID != "" && run.remoteID != alias) || strings.ContainsRune(raw, 0) {
		run.bindFailed = true
		return fmt.Errorf("native thread conflict")
	}
	if run.remoteID == alias && run.nativeID == raw {
		return nil
	}
	// The in-memory claim and its durable mapping must either both succeed
	// or both stay untouched. Never retarget an existing session.
	if s.store == nil {
		run.bindFailed = true
		return fmt.Errorf("session store unavailable")
	}
	if err := s.store.SetRemoteSessionID(run.id, raw); err != nil {
		run.bindFailed = true
		return err
	}
	run.nativeID, run.remoteID = raw, alias
	s.runs[alias] = run
	s.sessionsAt = time.Time{}
	return nil
}
func (s *Server) approvalRun(id, providerID string) (*detachedRun, bool) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	var chosen *detachedRun
	for _, run := range s.runs {
		if run.id != id && run.nativeID != id {
			continue
		}
		if providerID != "" && run.provider != "" && run.provider != providerID {
			continue
		}
		if chosen != nil && chosen != run {
			return nil, false
		}
		chosen = run
	}
	return chosen, true
}
