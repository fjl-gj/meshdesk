package server

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/discovery"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/e2ee"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/security"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/store"
)

func (s *Server) handleListSessions(w http.ResponseWriter, r *http.Request) {
	after, err := strconv.ParseInt(r.URL.Query().Get("afterTurn"), 10, 64)
	if err != nil {
		after = -1
	}
	rows, turns, cursor := s.sessionSnapshot(after)
	result := map[string]any{"sessions": rows}
	if err == nil {
		result["turnCursor"] = cursor
		if len(turns) > 0 {
			result["completedTurns"] = turns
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
	safeDir, err := security.ValidateWorkdir(body.Workdir, s.allowedDirs)
	if err != nil {
		writeEncryptedJSON(w, r, http.StatusForbidden, map[string]string{"error": err.Error()})
		return
	}
	sess := s.store.Create(body.ProviderID, strings.TrimSpace(body.Title), safeDir, strings.TrimSpace(body.Model))
	origin := provider.NormalizePreferredRuntime(body.OriginForm)
	if origin == "" {
		origin = provider.GetProviderPref(body.ProviderID).PreferredRuntime
	}
	if origin != "" {
		_ = s.store.SetOriginForm(sess.ID, origin)
		sess.OriginForm = origin
	}
	s.invalidateSessionsCache()
	s.emitHubEvent(HubEvent{
		Type:      "session_created",
		SessionID: sess.ID,
		Title:     sess.Title,
	})
	writeEncryptedJSON(w, r, http.StatusCreated, map[string]any{"session": sess})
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
	sliced := *sess
	sliced.Messages = append([]store.Message(nil), sess.Messages[start:end]...)
	sliced.TotalMessages = total
	sliced.StartIndex = start
	sliced.HasMore = start > 0
	if sess.RemoteSessionID != "" {
		go s.registry.WarmSession(sess.ProviderID, sess.RemoteSessionID, sess.Workdir, sess.OriginForm)
	}
	writeEncryptedJSON(w, r, http.StatusOK, map[string]any{
		"session": sliced,
		"queue":   s.listQueue(r.PathValue("id")),
	})
}

func (s *Server) handleDeleteSession(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	s.store.Delete(id)
	s.invalidateSessionsCache()
	s.emitHubEvent(HubEvent{Type: "session_deleted", SessionID: id})
	writeEncryptedJSON(w, r, http.StatusOK, map[string]bool{"deleted": true})
}

func (s *Server) dispatchOrEnqueueTurn(
	id string,
	sess *discovery.SessionDetail,
	prov provider.AgentProvider,
	workdir, prompt, model, effort, source string,
) (*detachedRun, bool, []QueuedTurn) {
	runCtx, cancel := context.WithTimeout(context.Background(), 30*time.Minute)
	run := newDetachedRun(id, sess.RemoteSessionID, prompt, cancel)
	registered, qSnap := s.tryRegisterRunOrEnqueue(run, &QueuedTurn{
		Prompt:          prompt,
		Model:           model,
		ReasoningEffort: effort,
		Source:          source,
	})
	if !registered {
		cancel()
		return nil, true, qSnap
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
	if sess.Source == "bridge" {
		_ = s.store.AppendMessage(id, "user", prompt, "")
	}
	s.markRunStart(id, sess.RemoteSessionID)
	s.invalidateSessionsCache()

	startedAt := time.Now()
	go func() {
		defer func() {
			cancel()
			s.markRunEnd(id, sess.RemoteSessionID)
			s.unregisterRun(run)
		}()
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
				msg := "已拒绝高风险操作"
				if aprErr != nil {
					msg = "高风险操作审批未通过：" + aprErr.Error()
				}
				outcome := "rejected"
				if aprErr != nil {
					outcome = "failed"
				}
				if runCtx.Err() == context.Canceled {
					outcome = "cancelled"
				}
				run.finish(provider.StreamEvent{Type: "error", Text: msg, Outcome: outcome})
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
		res, err := prov.RunTurn(runCtx, provider.TurnRequest{
			Prompt:          prompt,
			Workdir:         workdir,
			RemoteSessionID: sess.RemoteSessionID,
			OriginForm:      sess.OriginForm,
			Model:           model,
			ReasoningEffort: effort,
		}, func(evt provider.StreamEvent) {
			if sess.Source == "bridge" && evt.Type == "session" && evt.RemoteSessionID != "" {
				_ = s.store.SetRemoteSessionID(id, evt.RemoteSessionID)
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
		if sess.Source == "bridge" && res.RemoteSessionID != "" {
			_ = s.store.SetRemoteSessionID(id, res.RemoteSessionID)
		}
		if err == nil {
			err = runCtx.Err()
		}
		if err != nil {
			recordDiagLog(diagLogEntry{
				Action: "send_message", SessionID: id, Provider: sess.ProviderID,
				Model: model, Effort: effort, ElapsedMs: time.Since(startedAt).Milliseconds(),
				OK: false, Error: err.Error(),
			})
			outcome := "failed"
			if runCtx.Err() == context.Canceled {
				outcome = "cancelled"
			}
			run.finish(provider.StreamEvent{Type: "error", Text: err.Error(), Outcome: outcome})
			return
		}
		recordDiagLog(diagLogEntry{
			Action: "send_message", SessionID: id, Provider: sess.ProviderID,
			Model: model, Effort: effort, ElapsedMs: time.Since(startedAt).Milliseconds(),
			OK: true,
		})
		if sess.Source == "bridge" && res.AssistantText != "" {
			traceMu.Lock()
			savedThought := strings.TrimSpace(thoughtBuf.String())
			savedSteps := append([]store.ToolStep(nil), toolSteps...)
			traceMu.Unlock()
			_ = s.store.AppendAssistantMessage(id, res.AssistantText, res.RemoteSessionID, savedThought, savedSteps)
		}
		run.finish(provider.StreamEvent{Type: "done", RemoteSessionID: res.RemoteSessionID})
		go s.tryAdvanceQueue(id)
	}()
}

func (s *Server) tryAdvanceQueue(id string) {
	time.Sleep(180 * time.Millisecond)
	sess, ok := s.loadAnySession(id)
	if !ok {
		return
	}
	prov, ok := s.registry.Get(sess.ProviderID)
	if !ok {
		return
	}
	workdir := sess.Workdir
	if sess.Source == "bridge" {
		safeDir, err := security.ValidateWorkdir(workdir, s.allowedDirs)
		if err != nil {
			return
		}
		workdir = safeDir
	}
	var runCtx context.Context
	var cancel context.CancelFunc
	run, next, acquired := s.tryPopQueueAndRegisterRun(id, sess.RemoteSessionID, func(q QueuedTurn) *detachedRun {
		runCtx, cancel = context.WithTimeout(context.Background(), 30*time.Minute)
		return newDetachedRun(id, sess.RemoteSessionID, q.Prompt, cancel)
	})
	if !acquired {
		return
	}
	model := next.Model
	if model == "" {
		model = sess.Model
	}
	s.launchDetachedTurn(runCtx, cancel, run, id, sess, prov, workdir, next.Prompt, model, next.ReasoningEffort)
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
	replay, ch, done := run.subscribe()
	defer run.unsubscribe(ch)
	for _, evt := range replay {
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
			sendSSE(evt)
		}
	}
}

func (s *Server) handleSendMessage(w http.ResponseWriter, r *http.Request) {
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
	workdir := sess.Workdir
	if sess.Source == "bridge" {
		safeDir, err := security.ValidateWorkdir(workdir, s.allowedDirs)
		if err != nil {
			writeEncryptedJSON(w, r, http.StatusForbidden, map[string]string{"error": err.Error()})
			return
		}
		workdir = safeDir
	}

	var body struct {
		Prompt          string `json:"prompt"`
		Model           string `json:"model"`
		ReasoningEffort string `json:"reasoningEffort"`
	}
	if err := readEncryptedJSON(r, &body); err != nil || strings.TrimSpace(body.Prompt) == "" {
		writeEncryptedJSON(w, r, http.StatusBadRequest, map[string]string{"error": "prompt is required"})
		return
	}
	prompt := strings.TrimSpace(body.Prompt)
	model := strings.TrimSpace(body.Model)
	effort := strings.TrimSpace(body.ReasoningEffort)
	if model == "" && sess.RemoteSessionID == "" {
		model = sess.Model
	}
	run, queued, _ := s.dispatchOrEnqueueTurn(id, sess, prov, workdir, prompt, model, effort, "mobile")
	if queued {
		s.writeSingleEncryptedSSE(w, r, provider.StreamEvent{Type: "queued", Text: "已加入电脑端发送队列"})
		return
	}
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
	id := r.PathValue("id")
	qid := strings.TrimSpace(r.URL.Query().Get("qid"))
	rem := s.removeQueuedTurn(id, qid)
	writeEncryptedJSON(w, r, http.StatusOK, map[string]any{"queue": rem})
}

func (s *Server) handleFlushQueue(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	go s.tryAdvanceQueue(id)
	writeEncryptedJSON(w, r, http.StatusOK, map[string]any{"ok": true})
}

func (s *Server) handleStreamSession(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	remoteID := ""
	if sess, ok := s.loadAnySession(id); ok {
		remoteID = sess.RemoteSessionID
	}
	run := s.getRun(id, remoteID)
	s.pipeRunToEncryptedSSE(w, r, run)
}

func (s *Server) handleCancelSession(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	remoteID := ""
	if sess, ok := s.loadAnySession(id); ok {
		remoteID = sess.RemoteSessionID
	}
	if run := s.getRun(id, remoteID); run != nil {
		run.cancel()
		writeEncryptedJSON(w, r, http.StatusOK, map[string]bool{"cancelled": true})
		return
	}
	writeEncryptedJSON(w, r, http.StatusOK, map[string]bool{"cancelled": false})
}
