package server

import (
	"context"
	"net/http"
	"strings"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/discovery"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/messaging"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/telegrambot"
)

// An authenticated device id, local Studio, or the specific channel grant
// determines who can withdraw a turn. Never trust an owner from a payload.
type taskActor struct {
	local  bool
	device string
	wx     context.Context
	tg     *telegrambot.Job
}

// v2 requires a concrete run or queue item. A device/session ID alone cannot
// distinguish an earlier action from a request aimed at its successor.
const taskControlVersion = 2

func taskUpgradeRequired(field string) map[string]any {
	return map[string]any{
		"code": "task_control_upgrade_required", "taskControlVersion": taskControlVersion,
		"requiredField": field, "cancelled": false,
		"error": "任务未更改。请更新 MeshDesk Go 或刷新网页版后重试，也可在电脑端管理任务。",
	}
}

func httpActor(r *http.Request, local bool) taskActor {
	id, _ := r.Context().Value(ctxDeviceID).(string)
	return taskActor{local: local, device: id}
}
func (a taskActor) manages(level accessLevel, source, device string, binding context.Context, job *telegrambot.Job) bool {
	if level < chat {
		return false
	}
	switch {
	case a.wx != nil:
		return source == "weixin" && a.wx.Err() == nil && binding == a.wx
	case a.tg != nil:
		return source == "telegram" && job.Own() && a.tg.Grant == job.Grant && job.Grant.CanChat() && a.tg.Thread == job.Thread
	case a.local:
		return level == control || source == "desktop"
	default:
		return level == control || (source == "mobile" && a.device != "" && device == a.device)
	}
}

func (a taskActor) removable(level accessLevel, q QueuedTurn) bool {
	// Orphaned recovery drafts have no live grant to cancel. The local
	// machine owner may dismiss them without granting access to other runs.
	return (a.local && level >= chat && q.Interrupted) || a.manages(level, q.Source, q.device, q.binding, q.tg)
}

func (s *Server) canStop(a taskActor, level accessLevel, d *discovery.SessionDetail, run *detachedRun) bool {
	return run != nil && run.cancel != nil && run.provider == d.ProviderID && pathKey(run.dir) == pathKey(d.Workdir) &&
		(run.provider != "antigravity" || run.origin == "" || run.origin == d.OriginForm) &&
		a.manages(level, run.source, run.device, run.binding, run.tg)
}

func (q QueuedTurn) matches(d *discovery.SessionDetail) bool {
	return q.provider == d.ProviderID && pathKey(q.dir) == pathKey(d.Workdir) &&
		(q.origin == "" || q.origin == d.OriginForm) && (q.nativeID == "" || q.nativeID == d.RemoteSessionID)
}

func (s *Server) taskState(a taskActor, level accessLevel, d *discovery.SessionDetail) map[string]any {
	state := map[string]any{"canonicalSessionId": d.ID, "hasLiveRun": false, "canCancel": false, "taskControlVersion": taskControlVersion}
	s.mu.RLock()
	defer s.mu.RUnlock()
	run := s.runs[d.ID]
	if run == nil && d.RemoteSessionID != "" {
		run = s.runs[runAlias(d.ProviderID, d.Workdir, d.RemoteSessionID, d.OriginForm)]
	}
	if run != nil && run.provider == d.ProviderID && pathKey(run.dir) == pathKey(d.Workdir) {
		state["hasLiveRun"], state["runId"], state["canCancel"] = true, run.runID, s.canStop(a, level, d, run)
	}
	var visible []QueuedTurn
	for _, list := range [][]QueuedTurn{s.interrupted[d.ID], s.queues[d.ID]} {
		for _, q := range list {
			if q.provider != "" && !q.matches(d) {
				continue
			}
			q.CanRemove = a.removable(level, q)
			visible = append(visible, q)
		}
	}
	state["queue"] = visible
	return state
}

// A stop is a request. A later provider response can report that the work
// already completed. Revocation is definitive even if access is then restored.
func (s *Server) requestStop(run *detachedRun) {
	s.mu.Lock()
	run.stopRequested = true
	s.mu.Unlock()
	run.cancel()
}

func (s *Server) revokeTurn(run *detachedRun) {
	s.mu.Lock()
	run.revoked = true
	s.mu.Unlock()
	run.cancel()
}

func (s *Server) cancelTask(a taskActor, d *discovery.SessionDetail, expected string) (int, bool) {
	_, level := s.policy().resolve(d.Workdir)
	run := s.getRun(d.ID, runAlias(d.ProviderID, d.Workdir, d.RemoteSessionID, d.OriginForm))
	if run == nil && level == control && expected == "" {
		return 200, false
	}
	if run == nil && expected != "" {
		return 409, false
	}
	if !s.canStop(a, level, d, run) {
		return 403, false
	}
	if expected == "" || expected != run.runID {
		return 409, false
	}
	// Cancel the captured run only. A new turn may have acquired the slot.
	s.requestStop(run)
	return 200, true
}

func (s *Server) withdraw(a taskActor, d *discovery.SessionDetail, qid string) (int, int) {
	_, level := s.policy().resolve(d.Workdir)
	s.mu.Lock()
	id := d.ID
	removed := 0
	filter := func(items []QueuedTurn) []QueuedTurn {
		var keep []QueuedTurn
		for _, q := range items {
			if (qid == "" || q.ID == qid) && q.matches(d) && a.removable(level, q) {
				removed++
				continue
			}
			keep = append(keep, q)
		}
		return keep
	}
	old, held := s.queues[id], s.interrupted[id]
	next, rest := filter(old), filter(held)
	if removed == 0 {
		s.mu.Unlock()
		if qid != "" || len(old)+len(held) > 0 || level < control {
			return 403, 0
		}
		return 200, 0
	}
	if s.queues == nil {
		s.queues = map[string][]QueuedTurn{}
	}
	if s.interrupted == nil {
		s.interrupted = map[string][]QueuedTurn{}
	}
	s.queues[id], s.interrupted[id] = next, rest
	if !s.saveQueueLocked() {
		s.queues[id], s.interrupted[id] = old, held
		s.mu.Unlock()
		return 503, 0
	}
	if len(next) == 0 {
		delete(s.queues, id)
	}
	if len(rest) == 0 {
		delete(s.interrupted, id)
	}
	s.mu.Unlock()
	for _, q := range old {
		if q.tg.Own() && (qid == "" || q.ID == qid) && q.matches(d) && a.manages(level, q.Source, q.device, q.binding, q.tg) {
			go s.tgBot.Notify(q.tg, q.ID, q.Source, "cancelled", "")
		}
	}
	s.emitHubEvent(HubEvent{Type: "queue_changed", SessionID: id, QueueCount: len(next)})
	return 200, removed
}

func (s *Server) taskAction(w http.ResponseWriter, r *http.Request, id string, local, queue bool) {
	reply := func(code int, value any) {
		if local {
			writePlainJSON(w, code, value)
		} else {
			writeEncryptedJSON(w, r, code, value)
		}
	}
	d, ok := s.loadAnySession(id)
	if !ok {
		reply(404, map[string]string{"error": "会话不存在"})
		return
	}
	a := httpActor(r, local)
	if queue {
		qid := strings.TrimSpace(r.URL.Query().Get("qid"))
		if qid == "" {
			reply(http.StatusConflict, taskUpgradeRequired("qid"))
			return
		}
		status, n := s.withdraw(a, d, qid)
		if status != 200 {
			msg := "仅可撤回自己尚未执行的排队消息，请刷新"
			if status == 503 {
				msg = "队列保存失败，未撤回"
			}
			reply(status, map[string]string{"error": msg})
			return
		}
		_, level := s.policy().resolve(d.Workdir)
		if level < view {
			reply(403, map[string]string{"error": "项目权限已变化"})
			return
		}
		reply(200, map[string]any{"queue": s.taskState(a, level, d)["queue"], "removed": n})
		return
	}
	expected := strings.TrimSpace(r.URL.Query().Get("runId"))
	code, stopped := s.cancelTask(a, d, expected)
	if code == http.StatusConflict && expected == "" {
		reply(code, taskUpgradeRequired("runId"))
		return
	}
	if code != 200 {
		msg := "仅可停止本人发起的任务"
		if code == 409 {
			msg = "运行任务已变化，请刷新后重试"
		}
		reply(code, map[string]any{"error": msg, "cancelled": false})
		return
	}
	reply(200, map[string]bool{"cancelled": stopped})
}

func (b *chatBackend) stopBound(a taskActor, id, provider, dir, origin, runID string, queue bool) bool {
	d, ok := b.s.loadAnySession(id)
	if !ok || d.ProviderID != provider || pathKey(d.Workdir) != pathKey(dir) || (origin != "" && origin != d.OriginForm) {
		return false
	}
	if queue {
		_, n := b.s.withdraw(a, d, "")
		return n > 0
	}
	_, ok = b.s.cancelTask(a, d, runID)
	return ok
}
func (b *chatBackend) StopWeixin(ctx context.Context, ref messaging.Session, queue bool) bool {
	return ctx != nil && ctx.Err() == nil && b.stopBound(taskActor{wx: ctx}, ref.ID, ref.ProviderID, ref.Workdir, ref.OriginForm, ref.RunID, queue)
}
func (b *chatBackend) StopTelegram(job *telegrambot.Job, runID string, queue bool) bool {
	if job == nil || !job.Grant.CanChat() {
		return false
	}
	t := job.Target
	return b.stopBound(taskActor{tg: job}, t.ID, t.Provider, t.Dir, t.OriginForm, runID, queue)
}

func (s *Server) revokeDeviceTasks(device string) {
	if device == "" {
		return
	}
	s.mu.Lock()
	var events []HubEvent
	for id, q := range s.queues {
		keep := q[:0]
		for _, item := range q {
			if item.device != device {
				keep = append(keep, item)
			}
		}
		if len(keep) < len(q) {
			clear(q[len(keep):])
			s.queues[id] = keep
			events = append(events, HubEvent{Type: "queue_changed", SessionID: id, QueueCount: len(keep)})
		}
	}
	for _, r := range s.runs {
		if r.device == device && r.cancel != nil {
			r.revoked = true
			r.cancel()
		}
	}
	s.saveQueueLocked()
	s.mu.Unlock()
	for _, ev := range events {
		s.emitHubEvent(ev)
	}
}
