package server

import (
	"encoding/json"
	"fmt"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/discovery"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/store"
)

// handleLocalSessionsRoute serves loopback-only desktop UI session mirror endpoints:
//
//	GET  /local/sessions
//	POST /local/sessions
//	GET  /local/sessions/{id}
//	POST /local/sessions/{id}/messages
//	GET  /local/sessions/{id}/stream
//	POST /local/sessions/{id}/cancel
func (s *Server) handleLocalSessionsRoute(w http.ResponseWriter, r *http.Request) {
	rel := strings.TrimPrefix(r.URL.Path, "/local/sessions")
	rel = strings.TrimPrefix(rel, "/")
	if rel == "" && r.Method == http.MethodGet {
		writePlainJSON(w, http.StatusOK, map[string]any{
			"sessions": s.visibleSessions(s.listMergedSessions()),
		})
		return
	}
	if rel == "" && r.Method == http.MethodPost {
		s.handleLocalCreateSession(w, r)
		return
	}
	parts := strings.Split(rel, "/")
	id := parts[0]
	if id == "" {
		writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": "missing session id"})
		return
	}
	if !s.authorizeSession(w, r, id, strings.Join(parts[1:], "/"), false) {
		return
	}
	if len(parts) == 1 && r.Method == http.MethodGet {
		s.handleLocalGetSession(w, r, id)
		return
	}
	if len(parts) >= 2 {
		sub := "/" + strings.Join(parts[1:], "/")
		if s.handleLocalSessionGitRoute(w, r, id, sub) {
			return
		}
	}
	if len(parts) == 2 {
		switch {
		case parts[1] == "messages" && r.Method == http.MethodPost:
			s.handleLocalPrompt(w, r, id, false)
			return
		case parts[1] == "steer" && r.Method == http.MethodPost:
			s.handleLocalPrompt(w, r, id, true)
			return
		case parts[1] == "permission" && r.Method == http.MethodPost:
			s.handleLocalSetPermission(w, r, id)
			return
		case parts[1] == "stream" && r.Method == http.MethodGet:
			s.handleLocalStreamSession(w, r, id)
			return
		case parts[1] == "cancel" && r.Method == http.MethodPost:
			s.taskAction(w, r, id, true, false)
			return
		case parts[1] == "queue" && r.Method == http.MethodDelete:
			s.taskAction(w, r, id, true, true)
			return
		}
	}
	if len(parts) == 3 && parts[1] == "queue" && parts[2] == "flush" && r.Method == http.MethodPost {
		s.flushQueueRequest(w, r, id, true)
		return
	}
	writePlainJSON(w, http.StatusNotFound, map[string]string{"error": "not found"})
}

func (s *Server) handleLocalCreateSession(w http.ResponseWriter, r *http.Request) {
	var body struct {
		ProviderID     string `json:"providerId"`
		OriginForm     string `json:"originForm"`
		Title          string `json:"title"`
		Workdir        string `json:"workdir"`
		Model          string `json:"model"`
		WorktreeBranch string `json:"worktreeBranch"`
		PermissionMode string `json:"permissionMode"`
	}
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
		writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid json"})
		return
	}
	pid := strings.TrimSpace(body.ProviderID)
	if _, ok := s.registry.Get(pid); !ok {
		writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": "unknown providerId"})
		return
	}
	origin, err := s.sessionOrigin(pid, body.OriginForm)
	if err != nil {
		writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}
	level := chat
	if body.WorktreeBranch != "" || NormalizePermissionMode(body.PermissionMode) != "supervised" {
		level = control
	}
	resolve := s.newSessionDir
	if body.WorktreeBranch != "" {
		resolve = s.newProjectDir
	}
	safeDir, err := resolve(body.Workdir, level)
	if err != nil {
		writePlainJSON(w, http.StatusForbidden, map[string]string{"error": err.Error()})
		return
	}
	wtBranch := strings.TrimSpace(body.WorktreeBranch)
	if wtBranch != "" {
		wt, werr := s.createWorkspaceTree(r.Context(), safeDir, wtBranch)
		if werr != nil {
			writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": "创建隔离 Worktree 失败: " + werr.Error()})
			return
		}
		safeDir, err = s.projectDir(wt.Path, control)
		if err != nil {
			writePlainJSON(w, 403, map[string]string{"error": err.Error()})
			return
		}
		wtBranch = wt.Branch
	}
	var opts store.SessionOptions
	opts.OriginForm = origin
	opts.WorktreeBranch = wtBranch
	if strings.TrimSpace(body.PermissionMode) != "" {
		opts.PermissionMode = NormalizePermissionMode(body.PermissionMode)
	}
	sess, err := s.store.CreateSession(pid, strings.TrimSpace(body.Title), safeDir, strings.TrimSpace(body.Model), opts)
	if err != nil {
		msg := "会话未保存，请检查存储空间和文件权限"
		if wtBranch != "" {
			msg += "。已创建的工作树仍然保留"
		}
		writePlainJSON(w, 500, map[string]string{"error": msg})
		return
	}
	s.invalidateSessionsCache()
	s.emitHubEvent(HubEvent{
		Type:      "session_created",
		SessionID: sess.ID,
		Title:     sess.Title,
	})
	writePlainJSON(w, http.StatusCreated, map[string]any{"session": s.createdSession(sess)})
}

func (s *Server) handleLocalGetSession(w http.ResponseWriter, r *http.Request, id string) {
	sess, ok := s.loadAnySession(id)
	if !ok {
		writePlainJSON(w, http.StatusNotFound, map[string]string{"error": "session not found"})
		return
	}
	total := len(sess.Messages)
	end := total
	start := 0
	if lim, err := strconv.Atoi(strings.TrimSpace(r.URL.Query().Get("limit"))); err == nil && lim > 0 && end-lim > 0 {
		start = end - lim
	}
	_, access := s.policy().resolve(sess.Workdir)
	if access < view {
		writePlainJSON(w, 403, map[string]string{"error": accessError(access).Error()})
		return
	}
	sliced := *sess
	sliced.ProjectAccess = access.String()
	sliced.Messages = append([]store.Message(nil), sess.Messages[start:end]...)
	sliced.TotalMessages = total
	sliced.StartIndex = start
	sliced.HasMore = start > 0
	sliced.PermissionMode = s.permissionMode(permissionKey(sess.SessionSummary))
	sliced.ID = id
	s.rememberNativeTarget(taskActor{local: true}, id, sess, access)
	state := s.taskState(taskActor{local: true}, access, sess)
	state["session"] = sliced
	writePlainJSON(w, http.StatusOK, state)
}

func (s *Server) handleLocalPrompt(w http.ResponseWriter, r *http.Request, id string, steer bool) {
	sess, ok := s.loadAnySession(id)
	if !ok {
		writePlainJSON(w, http.StatusNotFound, map[string]string{"error": "session not found"})
		return
	}
	prov, ok := s.registry.Get(sess.ProviderID)
	if !ok {
		writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": "provider unavailable"})
		return
	}
	workdir, err := s.projectDir(sess.Workdir, chat)
	if err != nil {
		writePlainJSON(w, 403, map[string]string{"error": err.Error()})
		return
	}
	var body promptBody
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil || strings.TrimSpace(body.Prompt) == "" {
		writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": "prompt is required"})
		return
	}
	need := chat
	if steer {
		need = control
		// A legacy steer already carries a specific run ID. Verify its
		// captured scope before stopping it, even without a detail read.
		if body.ExpectedTarget == nil {
			body.ExpectedTarget = &promptTarget{sess.ProviderID, sess.Workdir, sess.OriginForm, sess.ID, control.String()}
		}
	}
	if !s.pinPrompt(taskActor{local: true}, id, sess, body.ExpectedTarget, need) {
		writePlainJSON(w, http.StatusConflict, map[string]string{"error": changedTarget})
		return
	}
	if steer && !s.stopForSteer(r, id, sess, *body.ExpectedTarget) {
		writePlainJSON(w, http.StatusConflict, map[string]string{"error": "未发送追问，请刷新并核对原任务与项目"})
		return
	}
	prompt := strings.TrimSpace(body.Prompt)
	model := strings.TrimSpace(body.Model)
	if model == "" {
		model = sess.Model
	}
	run, queued, _ := s.dispatchOrEnqueueTurn(id, sess, prov, workdir, prompt, model, strings.TrimSpace(body.ReasoningEffort), "desktop")
	if run == nil && !queued {
		writePlainJSON(w, 409, map[string]string{"error": "会话已变化、正在被网关使用或工作区正在恢复快照，请刷新后重试"})
		return
	}
	if queued {
		_, level := s.policy().resolve(workdir)
		if level < view {
			writePlainJSON(w, 403, map[string]string{"error": "项目权限已变化"})
			return
		}
		state := s.taskState(taskActor{local: true}, level, sess)
		state["queued"] = true
		writePlainJSON(w, http.StatusAccepted, state)
		return
	}
	w.Header().Set("X-MeshDesk-Run-ID", run.runID)
	w.Header().Set("X-MeshDesk-Can-Cancel", "true")
	s.pipeRunToPlainSSE(w, r, run)
}

func (s *Server) handleLocalStreamSession(w http.ResponseWriter, r *http.Request, id string) {
	s.pipeRunToPlainSSE(w, r, s.sessionStream(id))
}

func (s *Server) handleLocalSetPermission(w http.ResponseWriter, r *http.Request, id string) {
	var body struct {
		Mode           string        `json:"mode"`
		ExpectedTarget *promptTarget `json:"expectedTarget"`
	}
	if json.NewDecoder(r.Body).Decode(&body) != nil {
		writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid payload"})
		return
	}
	sess, ok := s.loadAnySession(id)
	if !ok || !s.pinPrompt(taskActor{local: true}, id, sess, body.ExpectedTarget, control) || !s.matchesTurnTarget(sess) {
		writePlainJSON(w, http.StatusConflict, map[string]string{"error": changedTarget})
		return
	}
	mode := s.setPermissionMode(permissionKey(sess.SessionSummary), body.Mode)
	if mode == "" {
		writePlainJSON(w, 500, map[string]string{"error": "会话权限未保存"})
		return
	}
	s.emitHubEvent(HubEvent{Type: "permission_changed", SessionID: id, Title: mode})
	writePlainJSON(w, http.StatusOK, map[string]any{"ok": true, "permissionMode": mode})
}

func (s *Server) stopForSteer(r *http.Request, id string, sess *discovery.SessionDetail, target promptTarget) bool {
	alias := runAlias(sess.ProviderID, sess.Workdir, sess.RemoteSessionID, sess.OriginForm)
	run := s.getRun(sess.ID, alias)
	expected := r.URL.Query().Get("runId")
	policy := s.policy()
	_, level := policy.resolve(sess.Workdir)
	if expected == "" || run == nil || expected != run.runID || level != control ||
		!s.canStop(taskActor{local: true}, level, sess, run) || !s.matchesTurnTarget(sess) {
		return false
	}
	s.mu.Lock()
	if s.runs[run.id] != run || run.stopRequested || run.revoked || s.policyEpoch != policy.epoch {
		s.mu.Unlock()
		return false
	}
	run.stopRequested = true
	s.mu.Unlock()
	run.cancel()
	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) && r.Context().Err() == nil {
		if current := s.getRun(sess.ID, alias); current != run {
			// Never resolve the follow-up to a different session or project
			// just because it now occupies the old public ID.
			fresh, ok := s.loadAnySession(id)
			return current == nil && ok && target.matches(fresh) && s.policy().epoch == policy.epoch
		}
		time.Sleep(40 * time.Millisecond)
	}
	return false
}

func (s *Server) pipeRunToPlainSSE(w http.ResponseWriter, r *http.Request, run *detachedRun) {
	w.Header().Set("Content-Type", "text/event-stream; charset=utf-8")
	w.Header().Set("Cache-Control", "no-cache")
	w.Header().Set("Connection", "keep-alive")
	w.Header().Set("X-Accel-Buffering", "no")

	flusher, _ := w.(http.Flusher)
	w.WriteHeader(http.StatusOK)
	_, _ = fmt.Fprint(w, ": connected\n\n")
	if flusher != nil {
		flusher.Flush()
	}
	writeEvt := func(evt provider.StreamEvent) {
		raw, _ := json.Marshal(evt)
		_, _ = fmt.Fprintf(w, "data: %s\n\n", raw)
		if flusher != nil {
			flusher.Flush()
		}
	}
	if run == nil {
		writeEvt(provider.StreamEvent{Type: "idle"})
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
		writeEvt(evt)
	}
	if done {
		return
	}
	for {
		select {
		case <-r.Context().Done():
			return
		case evt, ok := <-ch:
			if !ok {
				return
			}
			if !allowed() {
				return
			}
			writeEvt(evt)
		}
	}
}
