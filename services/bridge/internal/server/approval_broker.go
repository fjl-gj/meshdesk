package server

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"sort"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
)

type PendingApproval struct {
	ID         string    `json:"id"`
	SessionID  string    `json:"sessionId"`
	ProviderID string    `json:"providerId,omitempty"`
	Title      string    `json:"title"`
	Reason     string    `json:"reason"`
	Command    string    `json:"command,omitempty"`
	RiskLevel  string    `json:"riskLevel"` // high | critical
	CreatedAt  time.Time `json:"createdAt"`
	ExpiresAt  time.Time `json:"expiresAt"`
}

type approvalWaiter struct {
	item PendingApproval
	ch   chan bool
}

type approvalBroker struct {
	mu      sync.Mutex
	pending map[string]*approvalWaiter
	modes   map[string]string // sessionId -> supervised | auto_edits | full_access
	seq     atomic.Int64
}

func newApprovalBroker() *approvalBroker {
	return &approvalBroker{
		pending: make(map[string]*approvalWaiter),
		modes:   make(map[string]string),
	}
}

func NormalizePermissionMode(raw string) string {
	switch strings.ToLower(strings.TrimSpace(raw)) {
	case "auto_edits", "auto-edits", "auto":
		return "auto_edits"
	case "full_access", "full-access", "full":
		return "full_access"
	default:
		return "supervised"
	}
}

func (s *Server) SetSessionPermissionMode(sessID, mode string) string {
	norm := NormalizePermissionMode(mode)
	id := strings.TrimSpace(sessID)
	if id == "" {
		return norm
	}
	b := s.approvals()
	b.mu.Lock()
	b.modes[id] = norm
	b.mu.Unlock()
	if s.store != nil {
		s.store.SetPermissionMode(id, norm)
	}
	return norm
}

func (s *Server) GetSessionPermissionMode(sessID string) string {
	id := strings.TrimSpace(sessID)
	if id == "" {
		return "supervised"
	}
	b := s.approvals()
	b.mu.Lock()
	m := b.modes[id]
	b.mu.Unlock()
	if m != "" {
		return NormalizePermissionMode(m)
	}
	if s.store != nil {
		if sess, ok := s.store.Get(id); ok && sess.PermissionMode != "" {
			return NormalizePermissionMode(sess.PermissionMode)
		}
	}
	return "supervised"
}

func (s *Server) PendingApprovalSessionSet() map[string]bool {
	b := s.approvals()
	b.mu.Lock()
	defer b.mu.Unlock()
	out := make(map[string]bool, len(b.pending))
	for _, w := range b.pending {
		if w.item.SessionID != "" {
			out[w.item.SessionID] = true
		}
	}
	return out
}

func (s *Server) approvals() *approvalBroker {
	s.mu.Lock()
	if s.approvalHub == nil {
		s.approvalHub = newApprovalBroker()
	}
	b := s.approvalHub
	s.mu.Unlock()
	return b
}

func (s *Server) requestApproval(ctx context.Context, req provider.ApprovalPrompt) (bool, error) {
	b := s.approvals()
	id := fmt.Sprintf("apr_%d_%d", time.Now().UnixMilli(), b.seq.Add(1))
	now := time.Now()
	timeout := 5 * time.Minute
	cmd := strings.TrimSpace(req.Command)
	if runes := []rune(cmd); len(runes) > 320 {
		cmd = string(runes[:320]) + "..."
	}
	risk := req.RiskLevel
	if risk == "" {
		risk = "high"
	}
	title := strings.TrimSpace(req.Title)
	if title == "" {
		title = "高风险操作审批"
	}
	sessID := strings.TrimSpace(req.SessionID)
	if sessID != "" {
		if active := s.getRun(sessID, sessID); active != nil && active.id != "" {
			sessID = active.id
		}
	}
	mode := s.GetSessionPermissionMode(sessID)
	if mode == "full_access" {
		return true, nil
	}
	if mode == "auto_edits" && strings.ToLower(risk) != "critical" {
		return true, nil
	}
	item := PendingApproval{
		ID:         id,
		SessionID:  sessID,
		ProviderID: req.ProviderID,
		Title:      title,
		Reason:     req.Reason,
		Command:    cmd,
		RiskLevel:  risk,
		CreatedAt:  now,
		ExpiresAt:  now.Add(timeout),
	}
	w := &approvalWaiter{item: item, ch: make(chan bool, 1)}
	b.mu.Lock()
	b.pending[id] = w
	b.mu.Unlock()

	s.emitHubEvent(HubEvent{
		Type:      "approval_requested",
		SessionID: item.SessionID,
		Title:     item.Reason,
	})
	s.notifyWeixinApproval(item)

	defer func() {
		b.mu.Lock()
		_, stillThere := b.pending[id]
		if stillThere {
			delete(b.pending, id)
		}
		b.mu.Unlock()
		if stillThere {
			s.emitHubEvent(HubEvent{
				Type:      "approval_resolved",
				SessionID: item.SessionID,
			})
		}
	}()

	timer := time.NewTimer(timeout)
	defer timer.Stop()
	select {
	case approved := <-w.ch:
		return approved, nil
	case <-timer.C:
		return false, fmt.Errorf("审批超时（5分钟未响应）")
	case <-ctx.Done():
		return false, ctx.Err()
	}
}

func (s *Server) listPendingApprovals() []PendingApproval {
	b := s.approvals()
	b.mu.Lock()
	out := make([]PendingApproval, 0, len(b.pending))
	for _, w := range b.pending {
		out = append(out, w.item)
	}
	b.mu.Unlock()
	sort.Slice(out, func(i, j int) bool {
		return out[i].CreatedAt.Before(out[j].CreatedAt)
	})
	return out
}

func (s *Server) decideApproval(id string, approve bool) (PendingApproval, bool) {
	b := s.approvals()
	b.mu.Lock()
	w, ok := b.pending[id]
	if ok {
		delete(b.pending, id)
	}
	b.mu.Unlock()
	if !ok {
		return PendingApproval{}, false
	}
	select {
	case w.ch <- approve:
	default:
	}
	s.emitHubEvent(HubEvent{
		Type:      "approval_resolved",
		SessionID: w.item.SessionID,
		Title:     w.item.ID,
	})
	return w.item, true
}

func (s *Server) handleListApprovals(w http.ResponseWriter, r *http.Request) {
	writeEncryptedJSON(w, r, http.StatusOK, map[string]any{
		"items": s.listPendingApprovals(),
	})
}

func (s *Server) handleDecideApproval(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	var body struct {
		Decision string `json:"decision"`
	}
	if err := readEncryptedJSON(r, &body); err != nil {
		writeEncryptedJSON(w, r, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}
	approve := strings.EqualFold(strings.TrimSpace(body.Decision), "approve")
	item, ok := s.decideApproval(id, approve)
	if !ok {
		writeEncryptedJSON(w, r, http.StatusNotFound, map[string]string{"error": "approval not found or already resolved"})
		return
	}
	writeEncryptedJSON(w, r, http.StatusOK, map[string]any{
		"ok":       true,
		"approved": approve,
		"item":     item,
	})
}

func (s *Server) handleLocalListApprovals(w http.ResponseWriter) {
	writePlainJSON(w, http.StatusOK, map[string]any{
		"items": s.listPendingApprovals(),
	})
}

func (s *Server) handleLocalDecideApproval(w http.ResponseWriter, r *http.Request, id string) {
	var body struct {
		Decision string `json:"decision"`
	}
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
		writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid json"})
		return
	}
	approve := strings.EqualFold(strings.TrimSpace(body.Decision), "approve")
	item, ok := s.decideApproval(id, approve)
	if !ok {
		writePlainJSON(w, http.StatusNotFound, map[string]string{"error": "approval not found or already resolved"})
		return
	}
	writePlainJSON(w, http.StatusOK, map[string]any{
		"ok":       true,
		"approved": approve,
		"item":     item,
	})
}
