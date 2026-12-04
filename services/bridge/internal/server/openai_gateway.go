package server

import (
	"encoding/json"
	"fmt"
	"net/http"
	"strings"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/security"
	"github.com/google/uuid"
)

type gatewaySessionEntry struct {
	ProviderID      string
	RemoteSessionID string
	Workdir         string
	UpdatedAt       time.Time
}

func writeGatewayCORS(w http.ResponseWriter) {
	w.Header().Set("Access-Control-Allow-Origin", "*")
	w.Header().Set("Access-Control-Allow-Headers", "Content-Type, Authorization, X-MeshDesk-Session-Key, X-MeshDesk-Mode, X-MeshDesk-Workdir")
	w.Header().Set("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
}

// handleOpenAIModels serves GET /local/v1/models (OpenRouter-compatible local catalog).
func (s *Server) handleOpenAIModels(w http.ResponseWriter, r *http.Request) {
	writeGatewayCORS(w)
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

// handleOpenAIChatCompletions serves POST /local/v1/chat/completions.
func (s *Server) handleOpenAIChatCompletions(w http.ResponseWriter, r *http.Request) {
	writeGatewayCORS(w)
	var body struct {
		Model           string          `json:"model"`
		Messages        []openAIChatMsg `json:"messages"`
		Stream          bool            `json:"stream"`
		ReasoningEffort string          `json:"reasoning_effort"`
		SessionKey      string          `json:"session_key"`
		PermissionMode  string          `json:"permission_mode"`
		Workdir         string          `json:"workdir"`
	}
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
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
	dirs := s.getAllowedDirs()
	if rawDir == "" && len(dirs) > 0 {
		rawDir = dirs[0]
	}
	workdir, dirErr := security.ValidateWorkdir(rawDir, dirs)
	if dirErr != nil {
		writePlainJSON(w, http.StatusForbidden, map[string]any{"error": map[string]any{"message": dirErr.Error()}})
		return
	}

	var remoteSID string
	reused := false
	if sessionKey != "" {
		s.mu.RLock()
		if entry, ok := s.gwSessions[sessionKey]; ok && entry.ProviderID == provID {
			remoteSID = entry.RemoteSessionID
			reused = remoteSID != ""
		}
		s.mu.RUnlock()
	}
	prompt := buildGatewayPrompt(body.Messages, reused)
	if prompt == "" {
		writePlainJSON(w, http.StatusBadRequest, map[string]any{"error": map[string]any{"message": "messages cannot be empty"}})
		return
	}
	req := provider.TurnRequest{
		Prompt:          prompt,
		Workdir:         workdir,
		RemoteSessionID: remoteSID,
		Model:           modelID,
		ReasoningEffort: body.ReasoningEffort,
		PermissionMode:  permMode,
	}
	s.executeGatewayTurn(w, r, prov, provID, body.Model, sessionKey, workdir, body.Stream, req)
}

func (s *Server) saveGatewaySession(sessionKey, provID, remoteSID, workdir string) {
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
		Workdir:         workdir,
		UpdatedAt:       time.Now(),
	}
	s.mu.Unlock()
}

func (s *Server) executeGatewayTurn(
	w http.ResponseWriter,
	r *http.Request,
	prov provider.AgentProvider,
	provID, modelLabel, sessionKey, workdir string,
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
		res, err := prov.RunTurn(r.Context(), req, func(evt provider.StreamEvent) {
			if evt.Type == "thought" && evt.Text != "" {
				thoughtBuf.WriteString(evt.Text)
			} else if evt.Type == "session" && evt.RemoteSessionID != "" {
				s.saveGatewaySession(sessionKey, provID, evt.RemoteSessionID, workdir)
			}
		})
		if res.RemoteSessionID != "" {
			s.saveGatewaySession(sessionKey, provID, res.RemoteSessionID, workdir)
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

	sendChunk(map[string]any{"role": "assistant"}, nil)
	res, err := prov.RunTurn(r.Context(), req, func(evt provider.StreamEvent) {
		switch evt.Type {
		case "session":
			s.saveGatewaySession(sessionKey, provID, evt.RemoteSessionID, workdir)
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
	if res.RemoteSessionID != "" {
		s.saveGatewaySession(sessionKey, provID, res.RemoteSessionID, workdir)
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
