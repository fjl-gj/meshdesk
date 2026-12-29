package server

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/discovery"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
)

type PendingApproval struct {
	dir         string
	ProjectName string    `json:"projectName,omitempty"`
	ID          string    `json:"id"`
	SessionID   string    `json:"sessionId"`
	ProviderID  string    `json:"providerId,omitempty"`
	Title       string    `json:"title"`
	Reason      string    `json:"reason"`
	Command     string    `json:"command,omitempty"`
	RiskLevel   string    `json:"riskLevel"` // high | critical
	CreatedAt   time.Time `json:"createdAt"`
	ExpiresAt   time.Time `json:"expiresAt"`
}

type approvalWaiter struct {
	item PendingApproval
	ch   chan bool
}

type approvalBroker struct {
	mu      sync.Mutex
	pending map[string]*approvalWaiter
	modes   map[string]string // permissionKey -> supervised | auto_edits | full_access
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

// Bridge UUIDs have a fixed project. Native IDs may be reused across
// workspace indexes, so their in-memory overrides must include the scope.
func permissionKey(row discovery.SessionSummary) string {
	if !nativeLink(row.ID, row.ProviderID) {
		return row.ID
	}
	if row.Workdir == "" {
		return ""
	}
	return row.ID + "\x00" + row.OriginForm + "\x00" + pathKey(row.Workdir)
}

func (s *Server) permissionKeyForID(id string) string {
	id = strings.TrimSpace(id)
	for _, prefix := range nativePrefixes {
		if strings.HasPrefix(id, prefix) {
			if d, ok := s.loadAnySession(id); ok {
				return permissionKey(d.SessionSummary)
			}
			return ""
		}
	}
	return id
}

func (s *Server) SetSessionPermissionMode(sessID, mode string) string {
	return s.setPermissionMode(s.permissionKeyForID(sessID), mode)
}

func (s *Server) setPermissionMode(id, mode string) string {
	norm := NormalizePermissionMode(mode)
	if id == "" {
		return ""
	}
	b := s.approvals()
	b.mu.Lock()
	defer b.mu.Unlock()
	if s.store != nil && s.store.Has(id) && !s.store.SetPermissionMode(id, norm) {
		return ""
	}
	b.modes[id] = norm
	return norm
}

func (s *Server) GetSessionPermissionMode(sessID string) string {
	return s.permissionMode(s.permissionKeyForID(sessID))
}

func (s *Server) permissionMode(id string) string {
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
	return s.requestProjectApproval(ctx, "", req)
}
func (s *Server) requestProjectApproval(ctx context.Context, dir string, req provider.ApprovalPrompt) (bool, error) {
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
	var owner *detachedRun
	sessID := strings.TrimSpace(req.SessionID)
	if sessID != "" {
		active, unambiguous := s.approvalRun(sessID, req.ProviderID)
		if !unambiguous {
			return false, fmt.Errorf("无法唯一识别审批会话")
		}
		if active != nil && active.id != "" {
			owner = active
			if active.required == chat || (active.tg.Own() && (!active.tg.Grant.Control() || active.required != control)) {
				return false, fmt.Errorf("只读会话不允许授权操作")
			}
			sessID = active.id
		}
	}
	modeKey := sessID
	if s.store != nil && sessID != "" {
		d, ok := s.loadAnySession(sessID)
		if !ok || (req.ProviderID != "" && req.ProviderID != d.ProviderID) || (owner != nil && !owner.matchesRow(d.SessionSummary)) {
			return false, fmt.Errorf("审批与当前会话不匹配")
		}
		dir = d.Workdir
		modeKey = permissionKey(d.SessionSummary)
	}
	if s.store != nil {
		checkDir := s.projectDir
		if sessID == "" {
			checkDir = s.explicitDir
		}
		if _, err := checkDir(dir, control); err != nil {
			return false, err
		}
	}
	mode := s.permissionMode(modeKey)
	if mode == "full_access" {
		return true, nil
	}
	if mode == "auto_edits" && strings.ToLower(risk) != "critical" {
		return true, nil
	}
	item := PendingApproval{dir: dir, ProjectName: filepath.Base(dir),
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
	if item.SessionID != "" {
		// Approval prompts can contain commands and secrets. Do not copy
		// Telegram text into another third-party channel.
		if owner == nil || !owner.tg.Own() {
			s.notifyWeixinApproval(item)
		}
		if owner != nil && owner.tg != nil {
			go s.tgBot.Notify(owner.tg, owner.runID, owner.source, "approval", "")
		}
	}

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
		"items": s.authorizedApprovals(),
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
	item, ok := s.authorizedDecision(id, approve)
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
		"items": s.authorizedApprovals(),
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
	item, ok := s.authorizedDecision(id, approve)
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

func (s *Server) canApprove(item PendingApproval) bool {
	if item.dir != "" {
		if item.SessionID == "" {
			_, err := s.explicitDir(item.dir, control)
			return item.ProviderID == "terminal" && err == nil
		}
		if _, err := s.projectDir(item.dir, control); err != nil {
			return false
		}
		d, ok := s.loadAnySession(item.SessionID)
		return ok && (item.ProviderID == "" || item.ProviderID == d.ProviderID) && pathKey(d.Workdir) == pathKey(item.dir)
	}
	return item.SessionID != "" && s.sessionLevel(item.SessionID) >= control
}
func (s *Server) authorizedApprovals() []PendingApproval {
	items := s.listPendingApprovals()
	out := items[:0]
	for _, a := range items {
		if s.canApprove(a) {
			out = append(out, a)
		}
	}
	return out
}
func (s *Server) authorizedDecision(id string, approve bool) (PendingApproval, bool) {
	s.policyMu.Lock()
	defer s.policyMu.Unlock()
	for _, a := range s.authorizedApprovals() {
		if a.ID == id && time.Now().Before(a.ExpiresAt) {
			return s.decideApproval(id, approve)
		}
	}
	return PendingApproval{}, false
}
