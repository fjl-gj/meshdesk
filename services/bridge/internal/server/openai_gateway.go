package server

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"strings"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/discovery"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
	"github.com/google/uuid"
)

type gatewaySessionEntry struct {
	ProviderID      string
	RemoteSessionID string
	OriginForm      string
	Workdir         string
	UpdatedAt       time.Time
}

// handleOpenAIModels serves GET /local/v1/models (OpenRouter-compatible local catalog).
func (s *Server) handleOpenAIModels(w http.ResponseWriter, r *http.Request) {
	writeGatewayCORS(w, r)
	if !s.checkGatewayAuth(w, r) {
		return
	}
	now := time.Now().Unix()
	type modelCard struct {
		ID      string `json:"id"`
		Object  string `json:"object"`
		Created int64  `json:"created"`
		OwnedBy string `json:"owned_by"`
	}
	var data []modelCard
	for _, p := range s.registry.ListInfo() {
		if !p.Available {
			continue
		}
		data = append(data, modelCard{
			ID:      p.ID,
			Object:  "model",
			Created: now,
			OwnedBy: p.ID,
		})
		for _, m := range p.Models {
			if m.ID == "" {
				continue
			}
			data = append(data, modelCard{
				ID:      p.ID + "/" + m.ID,
				Object:  "model",
				Created: now,
				OwnedBy: p.ID,
			})
		}
	}
	writePlainJSON(w, http.StatusOK, map[string]any{
		"object": "list",
		"data":   data,
	})
}

func resolveGatewayModelRoute(rawModel string, reg *provider.Registry) (providerID, modelID string, err error) {
	raw := strings.TrimSpace(rawModel)
	if raw == "" {
		for _, info := range reg.ListInfo() {
			if info.Available {
				return info.ID, "", nil
			}
		}
		return "", "", fmt.Errorf("no available local agent provider found")
	}
	if idx := strings.Index(raw, "/"); idx > 0 {
		pid := strings.ToLower(strings.TrimSpace(raw[:idx]))
		mid := strings.TrimSpace(raw[idx+1:])
		if _, ok := reg.Get(pid); ok {
			if mid == "default" {
				mid = ""
			}
			return pid, mid, nil
		}
	}
	pid := strings.ToLower(raw)
	if _, ok := reg.Get(pid); ok {
		return pid, "", nil
	}
	return "", "", fmt.Errorf("unknown model route %q (expected '<provider>' or '<provider>/<model>')", raw)
}

type openAIChatMsg struct {
	Role    string `json:"role"`
	Content any    `json:"content"`
}

func extractMsgContent(raw any) string {
	switch v := raw.(type) {
	case string:
		return v
	case []any:
		var sb strings.Builder
		for _, item := range v {
			if m, ok := item.(map[string]any); ok {
				if txt, _ := m["text"].(string); txt != "" {
					if sb.Len() > 0 {
						sb.WriteString("\n")
					}
					sb.WriteString(txt)
				}
			}
		}
		return sb.String()
	default:
		return ""
	}
}

func buildGatewayPrompt(msgs []openAIChatMsg, reusedSession bool) string {
	if len(msgs) == 0 {
		return ""
	}
	if reusedSession {
		for i := len(msgs) - 1; i >= 0; i-- {
			if strings.EqualFold(msgs[i].Role, "user") {
				if txt := strings.TrimSpace(extractMsgContent(msgs[i].Content)); txt != "" {
					return txt
				}
			}
		}
	}
	var sb strings.Builder
	for _, m := range msgs {
		txt := strings.TrimSpace(extractMsgContent(m.Content))
		if txt == "" {
			continue
		}
		role := strings.ToLower(strings.TrimSpace(m.Role))
		if len(msgs) == 1 && role == "user" {
			return txt
		}
		sb.WriteString("[")
		sb.WriteString(role)
		sb.WriteString("]\n")
		sb.WriteString(txt)
		sb.WriteString("\n\n")
	}
	return strings.TrimSpace(sb.String())
}

// Hold policyMu only for admission. Revocation covers both kinds of wait
// (the conversation key and the workspace) as well as the running provider.
func (s *Server) registerGatewayTurn(rawDir, mode string, cancel context.CancelFunc) (*detachedRun, int, error) {
	s.policyMu.Lock()
	defer s.policyMu.Unlock()
	dir, err := s.newProjectDir(rawDir, chat)
	if err != nil {
		return nil, http.StatusForbidden, err
	}
	run := &detachedRun{dir: dir, required: chat, cancel: cancel}
	if mode != "readonly" {
		if _, err := s.explicitDir(dir, control); err == nil {
			run.required = control
		}
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.restoringLocked(dir) {
		return nil, http.StatusConflict, fmt.Errorf("项目正在恢复快照，请稍后重试")
	}
	if s.gwTurns == nil {
		s.gwTurns = make(map[*detachedRun]struct{})
	}
	s.gwTurns[run] = struct{}{}
	return run, 0, nil
}

func (s *Server) gatewayOrigin(provID string, entry gatewaySessionEntry, requested string) (string, error) {
	want := provider.NormalizePreferredRuntime(requested)
	if strings.TrimSpace(requested) != "" && want == "" {
		return "", fmt.Errorf("无效的会话来源，请选择桌面端或 CLI")
	}
	pinned := entry.OriginForm
	if provID == "antigravity" && entry.RemoteSessionID != "" && pinned == "" {
		// A pre-upgrade session key does not identify which data root owns
		// the native ID. Neither today's preference nor a caller can decide.
		form, err := discovery.ResolveAntigravityOrigin(s.brainDir, entry.RemoteSessionID)
		if err != nil || form == "" || strings.HasPrefix(entry.RemoteSessionID, "~cli~") || strings.HasPrefix(entry.RemoteSessionID, "~desktop~") {
			return "", fmt.Errorf("无法确认旧会话的唯一来源，请核对原会话或使用新的会话键")
		}
		pinned = form
	}
	if pinned != "" {
		if want != "" && pinned != want {
			return "", fmt.Errorf("该会话键已绑定其他来源，请使用新的会话键")
		}
		want = pinned
	}
	origin, err := s.sessionOrigin(provID, want)
	if err == nil && provID == "antigravity" && origin == "" {
		return "", fmt.Errorf("Antigravity 尚未就绪，请确认来源后重试")
	}
	return origin, err
}

// Caller holds s.mu. Gateway streams do not belong in s.runs: clients must
// neither attach to them nor take ownership of their cancellation.
func (s *Server) gatewayBusyLocked(alias string) bool {
	if alias != "" {
		for run := range s.gwTurns {
			if run.remoteID == alias {
				return true
			}
		}
	}
	return false
}

// Claim under the same lock used for Studio, mobile and messaging admission.
// This runs after the session-key and workspace waits. A known project must
// still match even if an earlier request already pinned the origin.
func (s *Server) claimGatewayNative(run *detachedRun, provID, origin, raw string) error {
	if raw == "" {
		return nil
	}
	if strings.ContainsRune(raw, 0) {
		return fmt.Errorf("无效的会话标识")
	}
	if provID == "antigravity" && !s.matchesAntigravityProject(origin, raw, run.dir, true) {
		return fmt.Errorf("无法确认会话与当前项目匹配，请核对原会话或使用新的会话键")
	}
	alias := runAlias(provID, run.dir, raw, origin)
	mirror := s.mirrorAlias(alias)
	s.mu.Lock()
	defer s.mu.Unlock()
	if run.remoteID == alias {
		return nil
	}
	if run.remoteID != "" || s.runs[alias] != nil || s.gatewayBusyLocked(alias) || s.mirrorBusyLocked(mirror) {
		return fmt.Errorf("原生会话已变化或正在使用，请稍后重试")
	}
	// Do not slip between unregistering the previous turn and starting the
	// next. The first queued prompt may predate the initial native binding.
	for id, items := range s.queues {
		if len(items) == 0 || items[0].provider != provID {
			continue
		}
		item := items[0]
		if item.nativeID == "" && s.store != nil {
			if row, ok := s.store.Get(id); ok {
				item.nativeID = row.RemoteSessionID
			}
		}
		if queued := runAlias(provID, item.dir, item.nativeID, item.origin); queued == alias || mirror.conflicts(queued) {
			return fmt.Errorf("原生会话已有排队任务，请稍后重试")
		}
	}
	run.remoteID, run.nativeID = alias, raw
	return nil
}

// handleOpenAIChatCompletions serves POST /local/v1/chat/completions.
func (s *Server) handleOpenAIChatCompletions(w http.ResponseWriter, r *http.Request) {
	writeGatewayCORS(w, r)
	if !s.checkGatewayAuth(w, r) {
		return
	}
	var body struct {
		Model           string          `json:"model"`
		Messages        []openAIChatMsg `json:"messages"`
		Stream          bool            `json:"stream"`
		ReasoningEffort string          `json:"reasoning_effort"`
		SessionKey      string          `json:"session_key"`
		PermissionMode  string          `json:"permission_mode"`
		Workdir         string          `json:"workdir"`
		OriginForm      string          `json:"origin_form"`
	}
	if err := json.NewDecoder(io.LimitReader(r.Body, 8<<20)).Decode(&body); err != nil {
		writePlainJSON(w, http.StatusBadRequest, map[string]any{"error": map[string]any{"message": "invalid json"}})
		return
	}
	provID, modelID, err := resolveGatewayModelRoute(body.Model, s.registry)
	if err != nil {
		writePlainJSON(w, http.StatusBadRequest, map[string]any{"error": map[string]any{"message": err.Error()}})
		return
	}
	prov, _ := s.registry.Get(provID)

	sessionKey := strings.TrimSpace(body.SessionKey)
	if sessionKey == "" {
		sessionKey = strings.TrimSpace(r.Header.Get("X-MeshDesk-Session-Key"))
	}
	permMode := strings.ToLower(strings.TrimSpace(body.PermissionMode))
	if permMode == "" {
		permMode = strings.ToLower(strings.TrimSpace(r.Header.Get("X-MeshDesk-Mode")))
	}
	if permMode == "" {
		permMode = "readonly" // Safe default for external local apps
	}
	rawDir := strings.TrimSpace(body.Workdir)
	if rawDir == "" {
		rawDir = strings.TrimSpace(r.Header.Get("X-MeshDesk-Workdir"))
	}
	ctx, cancel := context.WithCancel(r.Context())
	defer cancel()
	run, status, err := s.registerGatewayTurn(rawDir, permMode, cancel)
	if err != nil {
		writePlainJSON(w, status, map[string]any{"error": map[string]any{"message": err.Error()}})
		return
	}
	unlockKey, acquired := s.lockGatewaySession(ctx, sessionKey)
	defer func() {
		s.mu.Lock()
		delete(s.gwTurns, run)
		s.mu.Unlock()
		// Drop the native claim before waking the next same-key request.
		if acquired {
			unlockKey()
		}
	}()
	stopped := func() {
		writePlainJSON(w, http.StatusForbidden, map[string]any{"error": map[string]any{"message": "请求已取消或项目权限已变化，请核对后重试"}})
	}
	if !acquired {
		stopped()
		return
	}
	workdir := run.dir
	if run.required < control {
		permMode = "readonly"
	}
	var entry gatewaySessionEntry
	if sessionKey != "" {
		s.mu.RLock()
		entry = s.gwSessions[sessionKey]
		s.mu.RUnlock()
		if entry.RemoteSessionID != "" && (entry.ProviderID != provID || pathKey(entry.Workdir) != pathKey(workdir)) {
			writePlainJSON(w, http.StatusConflict, map[string]any{"error": map[string]any{"message": "该会话键已绑定其他项目或智能体，请为当前项目使用独立会话键"}})
			return
		}
	}
	prompt := buildGatewayPrompt(body.Messages, entry.RemoteSessionID != "")
	if prompt == "" {
		writePlainJSON(w, http.StatusBadRequest, map[string]any{"error": map[string]any{"message": "messages cannot be empty"}})
		return
	}
	if run.required == control {
		release, ok := s.acquireWriter(ctx, run)
		if !ok {
			stopped()
			return
		}
		defer run.releaseWriter(release)
	}
	origin, err := s.gatewayOrigin(provID, entry, body.OriginForm)
	if err == nil {
		err = s.claimGatewayNative(run, provID, origin, entry.RemoteSessionID)
	}
	if err != nil {
		writePlainJSON(w, http.StatusConflict, map[string]any{"error": map[string]any{"message": err.Error()}})
		return
	}
	run.provider, run.origin = provID, origin
	// Do not follow a retargeted directory or silently change an already
	// queued write into a different task.
	current, err := s.newProjectDir(rawDir, run.required)
	if ctx.Err() != nil || err != nil || pathKey(current) != pathKey(workdir) {
		stopped()
		return
	}
	req := provider.TurnRequest{
		Prompt:          prompt,
		Workdir:         workdir,
		RemoteSessionID: entry.RemoteSessionID,
		OriginForm:      origin,
		Model:           modelID,
		ReasoningEffort: body.ReasoningEffort,
		PermissionMode:  permMode,
	}
	// On the first turn the provider announces the native ID during the
	// stream. Claim it before exposing the binding. A provider cannot
	// change the identity of an already-running request.
	bind := func(raw string) {
		if raw == "" || ctx.Err() != nil {
			return
		}
		if raw != entry.RemoteSessionID {
			if err := s.claimGatewayNative(run, provID, origin, raw); err != nil {
				cancel()
				return
			}
		}
		s.saveGatewaySession(sessionKey, provID, raw, req)
	}
	// Persist a verified legacy binding even if a resumed provider does
	// not echo the existing session ID.
	if entry.RemoteSessionID != "" && entry.OriginForm == "" && origin != "" {
		s.saveGatewaySession(sessionKey, provID, entry.RemoteSessionID, req)
	}
	s.executeGatewayTurn(w, r.WithContext(ctx), run, prov, provID, body.Model, bind, body.Stream, req)
}

func (s *Server) saveGatewaySession(sessionKey, provID, remoteSID string, req provider.TurnRequest) {
	if sessionKey == "" || remoteSID == "" {
		return
	}
	s.mu.Lock()
	if s.gwSessions == nil {
		s.gwSessions = make(map[string]gatewaySessionEntry)
	}
	s.gwSessions[sessionKey] = gatewaySessionEntry{
		ProviderID:      provID,
		RemoteSessionID: remoteSID,
		OriginForm:      req.OriginForm,
		Workdir:         req.Workdir,
		UpdatedAt:       time.Now(),
	}
	s.persistGatewaySessionsLocked()
	s.mu.Unlock()
}

func (s *Server) executeGatewayTurn(
	w http.ResponseWriter,
	r *http.Request,
	run *detachedRun,
	prov provider.AgentProvider,
	provID, modelLabel string,
	bind func(string),
	stream bool,
	req provider.TurnRequest,
) {
	if modelLabel == "" {
		modelLabel = provID
	}
	compID := "chatcmpl-" + uuid.NewString()[:12]
	created := time.Now().Unix()

	if !stream {
		var thoughtBuf strings.Builder
		res, err := run.execute(prov, r.Context(), req, func(evt provider.StreamEvent) {
			if r.Context().Err() != nil {
				return
			}
			if evt.Type == "thought" && evt.Text != "" {
				if thoughtBuf.Len() < 64*1024 {
					thoughtBuf.WriteString(evt.Text)
				}
			} else if evt.Type == "session" && evt.RemoteSessionID != "" {
				bind(evt.RemoteSessionID)
			}
		})
		bind(res.RemoteSessionID)
		if r.Context().Err() != nil || !s.runProjectCurrent(run) {
			writePlainJSON(w, http.StatusForbidden, map[string]any{"error": map[string]any{"message": "请求已取消或项目权限已变化"}})
			return
		}
		if err != nil {
			writePlainJSON(w, http.StatusBadGateway, map[string]any{"error": map[string]any{"message": err.Error()}})
			return
		}
		msg := map[string]any{"role": "assistant", "content": res.AssistantText}
		if thoughtBuf.Len() > 0 {
			msg["reasoning_content"] = thoughtBuf.String()
		}
		writePlainJSON(w, http.StatusOK, map[string]any{
			"id":                  compID,
			"object":              "chat.completion",
			"created":             created,
			"model":               modelLabel,
			"meshdesk_session_id": res.RemoteSessionID,
			"choices": []map[string]any{{
				"index":         0,
				"message":       msg,
				"finish_reason": "stop",
			}},
		})
		return
	}

	w.Header().Set("Content-Type", "text/event-stream; charset=utf-8")
	w.Header().Set("Cache-Control", "no-cache")
	w.Header().Set("Connection", "keep-alive")
	w.Header().Set("X-Accel-Buffering", "no")
	w.WriteHeader(http.StatusOK)
	flusher, _ := w.(http.Flusher)

	sendChunk := func(delta map[string]any, finishReason any) {
		payload := map[string]any{
			"id":      compID,
			"object":  "chat.completion.chunk",
			"created": created,
			"model":   modelLabel,
			"choices": []map[string]any{{
				"index":         0,
				"delta":         delta,
				"finish_reason": finishReason,
			}},
		}
		raw, _ := json.Marshal(payload)
		_, _ = fmt.Fprintf(w, "data: %s\n\n", raw)
		if flusher != nil {
			flusher.Flush()
		}
	}

	allowed, closeStreamAccess := s.streamAccess(run)
	defer closeStreamAccess()
	sendChunk(map[string]any{"role": "assistant"}, nil)
	res, err := run.execute(prov, r.Context(), req, func(evt provider.StreamEvent) {
		if r.Context().Err() != nil {
			return
		}
		if !allowed() {
			run.cancel()
			return
		}
		switch evt.Type {
		case "session":
			bind(evt.RemoteSessionID)
		case "thought":
			if evt.Text != "" {
				sendChunk(map[string]any{"reasoning_content": evt.Text}, nil)
			}
		case "delta":
			if evt.Text != "" {
				sendChunk(map[string]any{"content": evt.Text}, nil)
			}
		}
	})
	bind(res.RemoteSessionID)
	if r.Context().Err() != nil || !allowed() {
		err = fmt.Errorf("请求已取消或项目权限已变化")
	}
	if err != nil {
		sendChunk(map[string]any{"content": "\n[error] " + err.Error()}, "stop")
	} else {
		sendChunk(map[string]any{}, "stop")
	}
	_, _ = fmt.Fprint(w, "data: [DONE]\n\n")
	if flusher != nil {
		flusher.Flush()
	}
}
