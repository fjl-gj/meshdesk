package server

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/discovery"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/e2ee"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/store"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/telegrambot"
)

func (s *Server) handleListSessions(w http.ResponseWriter, r *http.Request) {
	after, err := strconv.ParseInt(r.URL.Query().Get("afterTurn"), 10, 64)
	if err != nil {
		after = -1
	}
	rows, turns, cursor := s.sessionSnapshot(after)
	rows = s.visibleSessions(rows)
	result := map[string]any{"sessions": rows, "projects": (&chatBackend{s}).Projects()}
	if err == nil {
		result["turnCursor"] = cursor
		if len(turns) > 0 {
			allowed := map[string]discovery.SessionSummary{}
			for _, row := range rows {
				if parseAccess(row.ProjectAccess) >= view {
					allowed[row.ID] = row
				}
			}
			filtered := turns[:0]
			for _, t := range turns {
				if row, ok := allowed[t.SessionID]; ok && t.matchesRow(row) {
					filtered = append(filtered, t)
				}
			}
			result["completedTurns"] = filtered
		}
	}
	writeEncryptedJSON(w, r, http.StatusOK, result)
}

func (s *Server) handleCreateSession(w http.ResponseWriter, r *http.Request) {
	var body struct {
		ProviderID string `json:"providerId"`
		Title      string `json:"title"`
		Workdir    string `json:"workdir"`
		Model      string `json:"model"`
		OriginForm string `json:"originForm"`
	}
	if err := readEncryptedJSON(r, &body); err != nil {
		writeEncryptedJSON(w, r, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}
	if _, ok := s.registry.Get(body.ProviderID); !ok {
		writeEncryptedJSON(w, r, http.StatusBadRequest, map[string]string{"error": "unknown providerId"})
		return
	}
	safeDir, err := s.newSessionDir(body.Workdir, chat)
	if err != nil {
		writeEncryptedJSON(w, r, http.StatusForbidden, map[string]string{"error": err.Error()})
		return
	}

	origin, err := s.sessionOrigin(body.ProviderID, body.OriginForm)
	if err != nil {
		writeEncryptedJSON(w, r, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}
	sess, err := s.store.CreateSession(body.ProviderID, strings.TrimSpace(body.Title), safeDir, strings.TrimSpace(body.Model), store.SessionOptions{OriginForm: origin})
	if err != nil {
		writeEncryptedJSON(w, r, 500, map[string]string{"error": "会话未保存，请检查电脑端存储"})
		return
	}
	s.invalidateSessionsCache()
	s.emitHubEvent(HubEvent{
		Type:      "session_created",
		SessionID: sess.ID,
		Title:     sess.Title,
	})
	writeEncryptedJSON(w, r, http.StatusCreated, map[string]any{"session": s.createdSession(sess)})
}

func (s *Server) handleGetSession(w http.ResponseWriter, r *http.Request) {
	sess, ok := s.loadAnySession(r.PathValue("id"))
	if !ok {
		writeEncryptedJSON(w, r, http.StatusNotFound, map[string]string{"error": "session not found"})
		return
	}
	total := len(sess.Messages)
	end := total
	if rawBefore := strings.TrimSpace(r.URL.Query().Get("before")); rawBefore != "" {
		if b, err := strconv.Atoi(rawBefore); err == nil && b >= 0 && b < end {
			end = b
		}
	}
	start := 0
	if rawLimit := strings.TrimSpace(r.URL.Query().Get("limit")); rawLimit != "" {
		if lim, err := strconv.Atoi(rawLimit); err == nil && lim > 0 && end-lim > 0 {
			start = end - lim
		}
	}
	_, access := s.policy().resolve(sess.Workdir)
	if access < view {
		writeEncryptedJSON(w, r, 403, map[string]string{"error": accessError(access).Error()})
		return
	}
	sliced := *sess
	sliced.ProjectAccess = access.String()
	sliced.Messages = append([]store.Message(nil), sess.Messages[start:end]...)
	sliced.TotalMessages = total
	sliced.StartIndex = start
	sliced.HasMore = start > 0
	if access == control && sess.RemoteSessionID != "" && r.URL.Query().Get("resolveOnly") != "1" {
		go s.registry.WarmSession(sess.ProviderID, sess.RemoteSessionID, sess.Workdir, sess.OriginForm)
	}
	sliced.ID = r.PathValue("id")
	s.rememberNativeTarget(httpActor(r, false), sliced.ID, sess, access)
	state := s.taskState(httpActor(r, false), access, sess)
	state["session"] = sliced
	writeEncryptedJSON(w, r, http.StatusOK, state)
}

func (s *Server) handleDeleteSession(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	if status, msg := s.deleteIdleSession(id); status != 200 {
		writeEncryptedJSON(w, r, status, map[string]string{"error": msg})
		return
	}
	writeEncryptedJSON(w, r, http.StatusOK, map[string]bool{"deleted": true})
}

func (s *Server) deleteIdleSession(id string) (int, string) {
	s.sessionGate.Lock()
	defer s.sessionGate.Unlock()
	sess, ok := s.store.Get(id)
	if !ok {
		return 404, "只能删除由 Bridge 创建的会话"
	}
	alias := runAlias(sess.ProviderID, canonicalDir(sess.Workdir), sess.RemoteSessionID, sess.OriginForm)
	mirror := s.mirrorAlias(alias)
	s.mu.RLock()
	running := s.runs[id] != nil || (alias != "" && s.runs[alias] != nil) || s.gatewayBusyLocked(alias) || s.mirrorBusyLocked(mirror) || s.activeRuns[id] > 0
	queued := len(s.queues[id]) + len(s.interrupted[id])
	restoring := s.restoring[id] != ""
	s.mu.RUnlock()
	if restoring {
		return 409, "正在恢复快照，请稍后再删除"
	}
	pending := 0
	for _, a := range s.listPendingApprovals() {
		if a.SessionID == id {
			pending++
		}
	}
	if running || queued > 0 || pending > 0 {
		active := 0
		if running {
			active = 1
		}
		return 409, fmt.Sprintf("会话忙碌，运行 %d、排队 %d、待审批 %d，请先处理任务再删除", active, queued, pending)
	}
	if err := s.store.Delete(id); err != nil {
		return 500, "删除未保存，请检查电脑端存储"
	}
	b := s.approvals()
	b.mu.Lock()
	delete(b.modes, id)
	b.mu.Unlock()
	s.invalidateSessionsCache()
	s.emitHubEvent(HubEvent{Type: "session_deleted", SessionID: id})
	return 200, ""
}

func (s *Server) dispatchOrEnqueueTurn(
	id string,
	sess *discovery.SessionDetail,
	prov provider.AgentProvider,
	workdir, prompt, model, effort, source string, bindings ...context.Context,
) (*detachedRun, bool, []QueuedTurn) {
	var binding context.Context
	if len(bindings) > 0 {
		binding = bindings[0]
	}
	return s.dispatchChatTurn(id, sess, prov, workdir, prompt, model, effort, source, binding, nil)
}

// Snapshot each notification channel independently before the queue lock.
// Only the originating channel owns cancellation and may receive the answer.
func (s *Server) dispatchChatTurn(id string, sess *discovery.SessionDetail, prov provider.AgentProvider, workdir, prompt, model, effort, source string, binding context.Context, job *telegrambot.Job, device ...string) (*detachedRun, bool, []QueuedTurn) {
	if sess.ID != "" {
		id = sess.ID
	}
	if !s.matchesTurnTarget(sess) || pathKey(canonicalDir(workdir)) != pathKey(canonicalDir(sess.Workdir)) {
		return nil, false, nil
	}
	policy := s.policy()
	dir, required := policy.resolve(workdir)
	if sess.ProjectAccess == "chat" {
		required = min(required, chat)
	}
	if required < chat || pathKey(dir) != pathKey(canonicalDir(sess.Workdir)) || (binding != nil && binding.Err() != nil) {
		return nil, false, nil
	}
	if sess.Source == "bridge" && sess.RemoteSessionID == "" && sess.OriginForm == "" && nativePrefixes[sess.ProviderID] != "" {
		origin, err := s.sessionOrigin(sess.ProviderID, "")
		if err != nil || (origin == "" && sess.ProviderID == "antigravity") {
			return nil, false, nil
		}
		snapshot := *sess
		snapshot.OriginForm = origin
		sess = &snapshot
	}
	if sess.Source == "bridge" {
		s.sessionGate.Lock()
		defer s.sessionGate.Unlock()
		current, exists := s.store.Get(id)
		if !exists || current.ProviderID != sess.ProviderID || current.RemoteSessionID != sess.RemoteSessionID ||
			(current.OriginForm != "" && current.OriginForm != sess.OriginForm) || pathKey(canonicalDir(current.Workdir)) != pathKey(canonicalDir(workdir)) {
			return nil, false, nil
		}
		if current.OriginForm == "" && sess.OriginForm != "" && s.store.SetOriginForm(id, sess.OriginForm) != nil {
			return nil, false, nil
		}
	}
	workdir = canonicalDir(workdir)
	runCtx, cancel := context.WithTimeout(context.Background(), 30*time.Minute)
	if job == nil {
		job = s.tgBot.Observe(telegrambot.Target{ID: id, Provider: sess.ProviderID, Dir: workdir, OriginForm: sess.OriginForm})
	}
	run := newDetachedRun(id, runAlias(sess.ProviderID, workdir, sess.RemoteSessionID, sess.OriginForm), prompt, cancel)
	run.dir, run.provider, run.source, run.nativeID, run.binding = workdir, sess.ProviderID, source, sess.RemoteSessionID, binding
	run.origin = sess.OriginForm
	run.required = required
	if source == "mobile" && len(device) > 0 {
		run.device = device[0]
	}
	run.tg = job
	if job.Own() && !job.Grant.Control() {
		run.required = chat
	}
	if source == "weixin" {
		run.notify = binding
	} else {
		s.mu.RLock()
		mgr := s.wxBot
		s.mu.RUnlock()
		if mgr != nil {
			run.notify = mgr.Binding()
		}
	}
	registered, qSnap := s.tryRegisterRunOrEnqueue(run, &QueuedTurn{
		dir: workdir, provider: sess.ProviderID, binding: binding, notify: run.notify, tg: job, ceiling: run.required, device: run.device,
		origin: run.origin, nativeID: run.nativeID,
		Prompt:          prompt,
		Model:           model,
		ReasoningEffort: effort,
		Source:          source,
	}, policy.epoch)
	if !registered {
		cancel()
		return nil, len(qSnap) > 0, qSnap
	}
	s.launchDetachedTurn(runCtx, cancel, run, id, sess, prov, workdir, prompt, model, effort)
	return run, false, nil
}

func (s *Server) launchDetachedTurn(
	runCtx context.Context,
	cancel context.CancelFunc,
	run *detachedRun,
	id string,
	sess *discovery.SessionDetail,
	prov provider.AgentProvider,
	workdir, prompt, model, effort string,
) {

	alias := run.remoteID
	s.markRunStart(id, alias)
	s.invalidateSessionsCache()

	startedAt := time.Now()
	go func() {
		defer func() {
			cancel()
			s.markRunEnd(id, alias)
			s.unregisterRun(run)
			if len(s.listQueue(id)) > 0 {
				go s.tryAdvanceQueue(id)
			}
			s.notifyChatResult(run, sess)
		}()
		if run.tg.Own() {
			go s.trackTelegram(runCtx, run)
		}
		if run.binding != nil {
			stop := context.AfterFunc(run.binding, cancel)
			defer stop()
		}
		savedPrompt := false
		fail := func(outcome, notice string) {
			s.finishUnsuccessful(run, savedPrompt, provider.StreamEvent{
				Type: "error", Text: notice, Outcome: outcome,
			}, notice, "")
		}
		valid := func(allowStoppedResult bool) bool {
			// Admission may predate an approval, a writer wait or a snapshot.
			// Re-read the native identity before trusting the original grant.
			if sess.ProviderID == "antigravity" && !s.matchesTurnTarget(sess) {
				s.mu.Lock()
				run.pauseQueue = true
				s.mu.Unlock()
				fail("cancelled", "无法确认原生会话的项目或来源，后续任务已暂停，请刷新后重新选择")
				return false
			}
			if run.device != "" && s.auth != nil {
				if _, ok := s.auth.SharedKey(run.device); !ok {
					fail("cancelled", "设备已解除绑定，任务已取消。")
					return false
				}
			}
			s.mu.RLock()
			revoked := run.revoked
			s.mu.RUnlock()
			if path, a := s.policy().resolve(workdir); a < run.required || pathKey(path) != pathKey(workdir) || revoked || (run.binding != nil && run.binding.Err() != nil) || !s.tgBot.TopicCurrent(run.tg) {
				fail("cancelled", grantChangedNotice)
				return false
			}
			if !allowStoppedResult && runCtx.Err() != nil {
				if runCtx.Err() == context.DeadlineExceeded {
					fail("failed", failureNotice(runCtx.Err()))
				} else {
					fail("cancelled", "任务已停止。")
				}
				return false
			}
			return true
		}
		if !valid(false) {
			return
		}
		if sess.Source == "bridge" {
			if err := s.store.AppendTurnMessage(id, "", store.Message{
				Role: "user", Content: prompt, RunID: run.runID,
			}); err != nil {
				run.finish(provider.StreamEvent{Type: "error", Text: "消息未保存，任务未启动，请检查电脑端存储"})
				return
			}
			savedPrompt = true
		}
		if matched, level, reason := provider.EvaluateHighRisk(prompt); matched {
			run.publish(provider.StreamEvent{
				Type: "status",
				Text: "⚠️ 检测到高风险操作，等待人工审批：" + reason,
			})
			approved, aprErr := s.requestApproval(runCtx, provider.ApprovalPrompt{
				SessionID:  id,
				ProviderID: sess.ProviderID,
				Title:      sess.Title,
				Reason:     reason,
				Command:    prompt,
				RiskLevel:  level,
			})
			if aprErr != nil || !approved {
				if !valid(false) {
					return
				}
				if aprErr != nil {
					fail("failed", "高风险操作审批未通过，任务未启动。")
				} else {
					fail("rejected", "已拒绝高风险操作，任务未启动。")
				}
				return
			}
			run.publish(provider.StreamEvent{
				Type: "status",
				Text: "✅ 审批已通过，继续执行中...",
			})
		}
		var (
			traceMu    sync.Mutex
			thoughtBuf strings.Builder
			toolSteps  []store.ToolStep
		)
		if !valid(false) {
			return
		}
		mode := ""
		if run.required == chat {
			mode = "readonly"
		} else if run.required == control {
			release, acquired := s.acquireWriter(runCtx, run)
			if !acquired {
				if valid(false) {
					fail("cancelled", "等待工作区时已取消")
				}
				return
			}
			defer run.releaseWriter(release)
			if !valid(false) {
				return
			}
			if sess.ProviderID == "codex" {
				mode = s.permissionMode(permissionKey(sess.SessionSummary))
			}
			if err := s.capturePreTurnCheckpoint(runCtx, id, workdir); err != nil {
				if valid(false) {
					fail("failed", "无法建立修改前恢复点，请检查 Git 工作区和磁盘权限")
				}
				return
			}
			if !valid(false) {
				return
			}
			// Include the resulting tree in the writer's critical section.
			if gitWorkspace(workdir) {
				defer func() {
					if !run.writerBlocked {
						s.captureSessionCheckpointAsync(id, "Turn 完成自动快照")
					}
				}()
			}
		}
		if sess.Source == "bridge" && sess.RemoteSessionID == "" && sess.OriginForm != "" && nativePrefixes[sess.ProviderID] != "" {
			if _, err := s.sessionOrigin(sess.ProviderID, sess.OriginForm); err != nil {
				s.finishUnsuccessful(run, savedPrompt, provider.StreamEvent{Type: "error", Text: err.Error(), Outcome: "failed"},
					"会话来源不可用，请在电脑端检查智能体配置。", "")
				return
			}
		}
		// A provider may announce a native id before returning its result.
		// Reject any second, conflicting identity before publishing its data.
		acceptNative := func(raw string) bool {
			if raw != "" && (sess.Source == "bridge" || sess.RemoteSessionID != "") {
				if err := s.bindNativeRun(run, raw); err != nil {
					cancel()
					return false
				}
			}
			s.mu.RLock()
			failed := run.bindFailed
			s.mu.RUnlock()
			return !failed
		}
		res, err := run.execute(prov, runCtx, provider.TurnRequest{
			PermissionMode: mode,
			Approve: func(ctx context.Context, req provider.ApprovalPrompt) (bool, error) {
				if ctx.Err() != nil || s.getRun(id, "") != run || run.required != control {
					return false, nil
				}
				req.SessionID, req.ProviderID = id, sess.ProviderID
				return s.requestApproval(ctx, req)
			},
			Prompt:          prompt,
			Workdir:         workdir,
			RemoteSessionID: sess.RemoteSessionID,
			OriginForm:      sess.OriginForm,
			Model:           model,
			ReasoningEffort: effort,
		}, func(evt provider.StreamEvent) {
			if !acceptNative(evt.RemoteSessionID) {
				return
			}
			if evt.Type == "thought" && evt.Text != "" {
				traceMu.Lock()
				if thoughtBuf.Len() < 8192 {
					thoughtBuf.WriteString(evt.Text)
				}
				traceMu.Unlock()
			} else if evt.Type == "tool" {
				name := strings.TrimSpace(evt.ToolName)
				if name == "" {
					name = "tool"
				}
				traceMu.Lock()
				if len(toolSteps) < 24 {
					toolSteps = append(toolSteps, store.ToolStep{
						ToolName: name,
						Summary:  strings.TrimSpace(evt.Text),
					})
				}
				traceMu.Unlock()
			}
			run.publish(evt)
		})
		if !acceptNative(res.RemoteSessionID) || !s.runProjectCurrent(run) {
			s.mu.Lock()
			run.pauseQueue = true
			s.mu.Unlock()
			fail("failed", "会话关联冲突或保存失败，已暂停后续任务。请核对原生会话，勿重复执行")
			return
		}
		// A targeted stop may reach the provider after a terminal response.
		// Preserve the outcome, never the authority of a revoked caller.
		s.mu.RLock()
		cause, requestedStop := runCtx.Err(), run.stopRequested && !run.revoked
		s.mu.RUnlock()
		if errors.Is(err, provider.ErrCodexStopUnconfirmed) {
			s.mu.Lock()
			run.pauseQueue = true
			s.mu.Unlock()
		}
		if !valid(true) {
			return
		}
		if sess.ProviderID == "codex" && !errors.Is(err, provider.ErrCodexStopUnconfirmed) {
			if cause == context.Canceled && requestedStop {
				if !errors.Is(err, context.Canceled) {
					cause = nil // Codex returned a definitive completion or failure.
				}
			} else if cause != nil {
				err = cause
			}
		}
		if err == nil {
			err = cause
		}
		if err != nil {
			outcome, message, notice := "failed", err.Error(), failureNotice(err)
			partial := ""
			switch {
			case errors.Is(err, provider.ErrCodexStopUnconfirmed):
				message = "Codex 停止结果未确认，后续任务已暂停。请核对原生会话，勿重复执行"
				notice = message
			case errors.Is(err, provider.ErrCodexInterrupted):
				outcome = "cancelled"
				message = "Codex 任务已中断"
				notice = message
			case cause == context.Canceled || errors.Is(err, context.Canceled):
				outcome = "cancelled"
				message = "任务已停止。"
				notice = message
			}
			if savedPrompt && !errors.Is(err, provider.ErrCodexStopUnconfirmed) {
				partial = run.partialReply(res.AssistantText)
			}
			recordDiagLog(diagLogEntry{
				Action: "send_message", SessionID: id, Provider: sess.ProviderID,
				Model: model, Effort: effort, ElapsedMs: time.Since(startedAt).Milliseconds(),
				OK: false, Error: notice,
			})
			s.finishUnsuccessful(run, savedPrompt, provider.StreamEvent{
				Type: "error", Text: message, Outcome: outcome,
			}, notice, partial)
			return
		}
		if sess.Source == "bridge" && res.AssistantText != "" {
			traceMu.Lock()
			savedThought := strings.TrimSpace(thoughtBuf.String())
			savedSteps := append([]store.ToolStep(nil), toolSteps...)
			traceMu.Unlock()
			if s.store.AppendTurnMessage(id, res.RemoteSessionID, store.Message{
				Role: "assistant", Content: res.AssistantText, RunID: run.runID, Outcome: "succeeded",
				Thought: savedThought, ToolSteps: savedSteps,
			}) != nil {
				run.finish(provider.StreamEvent{Type: "error", Text: "任务已执行，但回复未保存，请核对结果，勿重复执行"})
				return
			}
		}
		recordDiagLog(diagLogEntry{
			Action: "send_message", SessionID: id, Provider: sess.ProviderID,
			Model: model, Effort: effort, ElapsedMs: time.Since(startedAt).Milliseconds(),
			OK: true,
		})
		run.mu.Lock()
		run.answer = res.AssistantText
		if run.answer == "" && (run.source == "weixin" || run.tg.Own()) {
			for _, evt := range run.events {
				if evt.Type == "delta" || evt.Type == "text" {
					run.answer += evt.Text
				}
			}
		}
		run.mu.Unlock()
		run.finish(provider.StreamEvent{Type: "done", RemoteSessionID: res.RemoteSessionID})
	}()
}

func (s *Server) tryAdvanceQueue(id string) {
	s.advanceQueue(id, nil, "")
}

func (s *Server) advanceQueue(id string, actor *taskActor, qid string) bool {
	if len(s.listQueue(id)) == 0 {
		return false
	}
	sess, ok := s.loadAnySession(id)
	if !ok || sess.ID != id {
		return false
	}
	prov, ok := s.registry.Get(sess.ProviderID)
	if !ok {
		return false
	}
	policy := s.policy()
	workdir, required := policy.resolve(sess.Workdir)
	if required < chat || pathKey(workdir) != pathKey(sess.Workdir) {
		return false
	}
	if actor != nil && (qid == "" || !s.matchesTurnTarget(sess)) {
		return false
	}
	alias := runAlias(sess.ProviderID, workdir, sess.RemoteSessionID, sess.OriginForm)
	var runCtx context.Context
	var cancel context.CancelFunc
	run, next, acquired := s.tryPopQueueAndRegisterRun(id, alias, func(q QueuedTurn) *detachedRun {
		runCtx, cancel = context.WithTimeout(context.Background(), 30*time.Minute)
		run := newDetachedRun(id, alias, q.Prompt, cancel)
		run.device = q.device
		run.origin = sess.OriginForm
		run.required = required
		run.tg = q.tg
		if q.ceiling == chat {
			run.required = chat
		}
		run.dir, run.provider, run.source, run.nativeID, run.binding, run.notify = workdir, sess.ProviderID, q.Source, sess.RemoteSessionID, q.binding, q.notify
		return run
	}, func(q QueuedTurn) bool {
		return s.policyEpoch == policy.epoch && (actor == nil || (q.ID == qid && !q.Interrupted && q.matches(sess) && actor.removable(required, q)))
	})
	if !acquired {
		if cancel != nil {
			cancel()
		}
		return false
	}
	wrongTarget := !s.matchesTurnTarget(sess) || (next.tg.Own() && (s.canonicalSessionID(next.tg.Target.ID) != id || next.tg.Target.Provider != sess.ProviderID || pathKey(next.tg.Target.Dir) != pathKey(workdir) || (next.tg.Target.OriginForm != "" && next.tg.Target.OriginForm != sess.OriginForm)))
	if wrongTarget || !next.matches(sess) ||
		(next.binding != nil && next.binding.Err() != nil) {
		cancel()
		run.finish(provider.StreamEvent{Type: "error", Text: "会话目标已变化，已取消排队消息", Outcome: "cancelled"})
		s.unregisterRun(run)
		s.notifyChatResult(run, sess)
		if actor == nil {
			go s.tryAdvanceQueue(id)
		}
		return false
	}
	model := next.Model
	if model == "" {
		model = sess.Model
	}
	s.launchDetachedTurn(runCtx, cancel, run, id, sess, prov, workdir, next.Prompt, model, next.ReasoningEffort)
	return true
}

func (s *Server) pipeRunToEncryptedSSE(w http.ResponseWriter, r *http.Request, run *detachedRun) {
	w.Header().Set("Content-Type", "text/event-stream; charset=utf-8")
	w.Header().Set("Cache-Control", "no-cache")
	w.Header().Set("Connection", "keep-alive")
	w.Header().Set("X-Accel-Buffering", "no")

	key, aad := reqCrypto(r)
	flusher, _ := w.(http.Flusher)
	w.WriteHeader(http.StatusOK)
	_, _ = fmt.Fprint(w, ": connected\n\n")
	if flusher != nil {
		flusher.Flush()
	}
	var (
		sseMu     sync.Mutex
		sseClosed bool
	)
	defer func() {
		sseMu.Lock()
		sseClosed = true
		sseMu.Unlock()
	}()
	sendSSE := func(evt provider.StreamEvent) {
		sseMu.Lock()
		defer sseMu.Unlock()
		if sseClosed {
			return
		}
		plain, _ := json.Marshal(evt)
		env, err := e2ee.Encrypt(key, plain, aad)
		if err != nil {
			return
		}
		raw, _ := json.Marshal(env)
		_, _ = fmt.Fprintf(w, "data: %s\n\n", raw)
		if flusher != nil {
			flusher.Flush()
		}
	}
	if run == nil {
		sendSSE(provider.StreamEvent{Type: "idle"})
		return
	}
	allowed, closeStreamAccess := s.streamAccess(run)
	defer closeStreamAccess()
	replay, ch, done := run.subscribe()
	defer run.unsubscribe(ch)
	for _, evt := range replay {
		if !allowed() {
			return
		}
		sendSSE(evt)
	}
	if done {
		return
	}
	keepalive := time.NewTicker(15 * time.Second)
	defer keepalive.Stop()
	for {
		select {
		case <-r.Context().Done():
			return
		case <-keepalive.C:
			sseMu.Lock()
			if !sseClosed {
				_, _ = fmt.Fprint(w, ": keepalive\n\n")
				if flusher != nil {
					flusher.Flush()
				}
			}
			sseMu.Unlock()
		case evt, ok := <-ch:
			if !ok {
				return
			}
			if !allowed() {
				return
			}
			sendSSE(evt)
		}
	}
}

func (s *Server) handleSendMessage(w http.ResponseWriter, r *http.Request) {
	trace := deliveryLog(r)
	trace("received")
	admitted := false
	defer func() {
		if !admitted {
			trace("rejected")
		}
	}()
	id := r.PathValue("id")
	sess, ok := s.loadAnySession(id)
	if !ok {
		writeEncryptedJSON(w, r, http.StatusNotFound, map[string]string{"error": "session not found"})
		return
	}
	prov, ok := s.registry.Get(sess.ProviderID)
	if !ok {
		writeEncryptedJSON(w, r, http.StatusBadRequest, map[string]string{"error": "provider unavailable"})
		return
	}
	workdir, err := s.projectDir(sess.Workdir, chat)
	if err != nil {
		writeEncryptedJSON(w, r, 403, map[string]string{"error": err.Error()})
		return
	}
	var body promptBody
	if err := readEncryptedJSON(r, &body); err != nil || strings.TrimSpace(body.Prompt) == "" {
		writeEncryptedJSON(w, r, http.StatusBadRequest, map[string]string{"error": "prompt is required"})
		return
	}
	if !s.pinPrompt(httpActor(r, false), id, sess, body.ExpectedTarget, chat) {
		writeEncryptedJSON(w, r, http.StatusConflict, map[string]string{"error": changedTarget})
		return
	}
	prompt := strings.TrimSpace(body.Prompt)
	model := strings.TrimSpace(body.Model)
	effort := strings.TrimSpace(body.ReasoningEffort)
	if model == "" && sess.RemoteSessionID == "" {
		model = sess.Model
	}
	run, queued, _ := s.dispatchChatTurn(id, sess, prov, workdir, prompt, model, effort, "mobile", nil, nil, httpActor(r, false).device)
	if run == nil && !queued {
		writeEncryptedJSON(w, r, 409, map[string]string{"error": "会话已变化、正在被网关使用或工作区正在恢复快照，请刷新后重试"})
		return
	}
	admitted = true
	if queued {
		trace("queued")
		s.writeSingleEncryptedSSE(w, r, provider.StreamEvent{Type: "queued", Text: "已加入电脑端发送队列"})
		return
	}
	trace("accepted")
	s.pipeRunToEncryptedSSE(w, r, run)
}

func (s *Server) writeSingleEncryptedSSE(w http.ResponseWriter, r *http.Request, evt provider.StreamEvent) {
	w.Header().Set("Content-Type", "text/event-stream; charset=utf-8")
	w.Header().Set("Cache-Control", "no-cache")
	w.Header().Set("Connection", "keep-alive")
	key, aad := reqCrypto(r)
	flusher, _ := w.(http.Flusher)
	w.WriteHeader(http.StatusOK)
	plain, _ := json.Marshal(evt)
	if env, err := e2ee.Encrypt(key, plain, aad); err == nil {
		raw, _ := json.Marshal(env)
		_, _ = fmt.Fprintf(w, "data: %s\n\n", raw)
	}
	if flusher != nil {
		flusher.Flush()
	}
}

func (s *Server) handleDeleteQueue(w http.ResponseWriter, r *http.Request) {
	s.taskAction(w, r, r.PathValue("id"), false, true)
}

func (s *Server) handleFlushQueue(w http.ResponseWriter, r *http.Request) {
	s.flushQueueRequest(w, r, r.PathValue("id"), false)
}

func (s *Server) flushQueueRequest(w http.ResponseWriter, r *http.Request, id string, local bool) {
	actor := httpActor(r, local)
	qid := strings.TrimSpace(r.URL.Query().Get("qid"))
	code, data := http.StatusOK, map[string]any{"ok": true}
	if qid == "" {
		code, data = http.StatusConflict, taskUpgradeRequired("qid")
	} else if !s.advanceQueue(s.canonicalSessionID(id), &actor, qid) {
		code, data = http.StatusConflict, map[string]any{"error": "队首任务已变化、无法操作或仍有任务运行，请刷新后重试"}
	}
	if local {
		writePlainJSON(w, code, data)
		return
	}
	writeEncryptedJSON(w, r, code, data)
}

func (s *Server) sessionStream(id string) *detachedRun {
	sess, ok := s.loadAnySession(id)
	if !ok {
		return nil
	}
	run := s.getRun(sess.ID, runAlias(sess.ProviderID, sess.Workdir, sess.RemoteSessionID, sess.OriginForm))
	if !run.matchesRow(sess.SessionSummary) {
		return nil
	}
	return run
}

func (s *Server) handleStreamSession(w http.ResponseWriter, r *http.Request) {
	s.pipeRunToEncryptedSSE(w, r, s.sessionStream(r.PathValue("id")))
}

func (s *Server) handleCancelSession(w http.ResponseWriter, r *http.Request) {
	s.taskAction(w, r, r.PathValue("id"), false, false)
}
