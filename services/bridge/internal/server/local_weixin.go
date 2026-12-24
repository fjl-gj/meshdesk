package server

import (
	"context"
	"fmt"
	"net/http"
	"path/filepath"
	"strings"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/discovery"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/weixinbot"
	"time"
)

type serverWeixinBackend struct {
	s *Server
}

func (b *serverWeixinBackend) DeviceName() string {
	b.s.mu.RLock()
	defer b.s.mu.RUnlock()
	return b.s.deviceName
}

func (b *serverWeixinBackend) ListSessions() []weixinbot.SessionRef {
	sums := b.s.visibleSessions(b.s.listMergedSessions())
	out := make([]weixinbot.SessionRef, 0, len(sums))
	infos := make(map[string]provider.ProviderInfo)
	for _, sum := range sums {
		if _, ok := infos[sum.ProviderID]; !ok && b.s.registry != nil {
			if p, ok := b.s.registry.Get(sum.ProviderID); ok {
				infos[sum.ProviderID] = p.Info()
			}
		}
		out = append(out, b.project(sum, infos[sum.ProviderID]))
	}
	return out
}
func (b *serverWeixinBackend) project(sum discovery.SessionSummary, info provider.ProviderInfo) weixinbot.SessionRef {
	queue := 0
	if sum.ProjectAccess != "locked" {
		queue = len(b.s.listQueue(sum.ID))
	}
	return weixinbot.SessionRef{ID: sum.ID, ProviderID: sum.ProviderID, ProviderLbl: info.Name, ProjectName: sum.ProjectName, Workdir: sum.Workdir, Title: sum.Title,
		OriginForm: sum.OriginForm, CanChat: info.Available && parseAccess(sum.ProjectAccess) >= chat, Access: sum.ProjectAccess,
		Running: sum.Running, Queue: queue, Pending: sum.HasPendingApproval, Outcome: sum.Outcome, UpdatedAt: sum.UpdatedAt}
}
func (b *serverWeixinBackend) ResolveSession(id string) (weixinbot.SessionRef, bool) {
	d, ok := b.s.loadAnySession(id)
	if !ok {
		return weixinbot.SessionRef{}, false
	}
	rows := b.s.visibleSessions([]discovery.SessionSummary{d.SessionSummary})
	if len(rows) == 0 {
		return weixinbot.SessionRef{}, false
	}
	row := rows[0]
	var info provider.ProviderInfo
	if p, ok := b.s.registry.Get(row.ProviderID); ok {
		info = p.Info()
	}
	if row.ProjectAccess != "locked" {
		b.s.mu.RLock()
		for i := len(b.s.recentRuns) - 1; i >= 0; i-- {
			t := b.s.recentRuns[i]
			if t.SessionID == row.ID {
				row.Outcome = t.Outcome
				break
			}
		}
		b.s.mu.RUnlock()
		row.HasPendingApproval = row.ProjectAccess == "control" && b.s.PendingApprovalSessionSet()[row.ID]
	}
	return b.project(row, info), true
}

func (b *serverWeixinBackend) ListProviders() []string {
	if b.s.registry == nil {
		return nil
	}
	var out []string
	for _, info := range b.s.registry.ListInfo() {
		if info.Available {
			out = append(out, info.ID)
		}
	}
	return out
}

func (b *serverWeixinBackend) CreateSession(providerID, workdir, title string) (weixinbot.SessionRef, error) {
	if b.s.registry == nil {
		return weixinbot.SessionRef{}, fmt.Errorf("provider registry unavailable")
	}
	p, ok := b.s.registry.Get(providerID)
	if !ok {
		return weixinbot.SessionRef{}, fmt.Errorf("未知智能体 %q（可用：%s）", providerID, strings.Join(b.ListProviders(), ", "))
	}
	info := p.Info()
	if !info.Available {
		return weixinbot.SessionRef{}, fmt.Errorf("智能体 %s 尚未在本机就绪", info.Name)
	}
	safeDir, err := b.s.newProjectDir(workdir, chat)
	if err != nil {
		return weixinbot.SessionRef{}, err
	}
	sess := b.s.store.Create(providerID, strings.TrimSpace(title), safeDir, "")
	b.s.invalidateSessionsCache()
	b.s.emitHubEvent(HubEvent{Type: "session_created", SessionID: sess.ID, Title: sess.Title})
	return weixinbot.SessionRef{
		ID:          sess.ID,
		ProviderID:  sess.ProviderID,
		ProviderLbl: info.Name,
		ProjectName: filepath.Base(safeDir),
		Workdir:     safeDir,
		Title:       sess.Title,
		CanChat:     true, Access: b.s.sessionLevel(sess.ID).String(),
	}, nil
}

func (b *serverWeixinBackend) StartTurn(ctx context.Context, ref weixinbot.SessionRef, prompt string) (bool, error) {
	if ctx.Err() != nil {
		return false, ctx.Err()
	}
	sess, ok := b.s.loadAnySession(ref.ID)
	if !ok || sess.ProviderID != ref.ProviderID || pathKey(sess.Workdir) != pathKey(ref.Workdir) {
		return false, fmt.Errorf("会话目标已变化，请重新选择")
	}
	prov, ok := b.s.registry.Get(sess.ProviderID)
	if !ok || !prov.Info().Available {
		return false, fmt.Errorf("智能体当前不可用")
	}
	dir, err := b.s.projectDir(sess.Workdir, chat)
	if err != nil {
		return false, err
	}
	_, queued, _ := b.s.dispatchOrEnqueueTurn(ref.ID, sess, prov, dir, prompt, sess.Model, "", "weixin", ctx)
	return queued, nil
}
func (b *serverWeixinBackend) History(ref weixinbot.SessionRef, n int, last bool) (string, error) {
	d, ok := b.s.loadAnySession(ref.ID)
	if !ok || d.ProviderID != ref.ProviderID || pathKey(d.Workdir) != pathKey(ref.Workdir) {
		return "", fmt.Errorf("会话已变化，请重新选择")
	}
	if _, err := b.s.projectDir(d.Workdir, view); err != nil {
		return "", err
	}
	start := 0
	for i := len(d.Messages) - 1; i >= 0; i-- {
		m := d.Messages[i]
		if last && m.Role == "assistant" && strings.TrimSpace(m.Content) != "" {
			return m.Content, nil
		}
		if !last && m.Role == "user" {
			n--
			if n == 0 {
				start = i
				break
			}
		}
	}
	if last {
		return "", nil
	}
	var sb strings.Builder
	for _, m := range d.Messages[start:] {
		if m.Role == "user" {
			sb.WriteString("我 · ")
		} else if m.Role == "assistant" {
			sb.WriteString("助手 · ")
		} else {
			continue
		}
		sb.WriteString(m.Content + "\n")
	}
	return strings.TrimSpace(sb.String()), nil
}
func (s *Server) notifyWeixinResult(run *detachedRun, sess *discovery.SessionDetail) {
	s.mu.RLock()
	mgr := s.wxBot
	s.mu.RUnlock()
	if mgr == nil || run.notify == nil {
		return
	}
	run.mu.Lock()
	reply, outcome := run.answer, run.outcome
	run.mu.Unlock()
	ref := weixinbot.SessionRef{ID: run.id, Workdir: sess.Workdir, ProviderID: sess.ProviderID}
	go mgr.NotifyResult(run.notify, ref, run.source == "weixin", outcome, reply, time.Since(run.started))
}

func (b *serverWeixinBackend) StopSession(sessionID string) bool {
	if b.s.sessionLevel(sessionID) < control {
		return false
	}
	remoteID := ""
	if sess, ok := b.s.loadAnySession(sessionID); ok {
		remoteID = runAlias(sess.ProviderID, sess.Workdir, sess.RemoteSessionID)
	}
	if run := b.s.getRun(sessionID, remoteID); run != nil && run.cancel != nil {
		run.cancel()
		return true
	}
	return false
}

func (b *serverWeixinBackend) ListApprovals() []weixinbot.ApprovalRef {
	items := b.s.authorizedApprovals()
	out := make([]weixinbot.ApprovalRef, 0, len(items))
	for _, a := range items {
		if a.SessionID == "" {
			continue
		}
		out = append(out, weixinbot.ApprovalRef{
			ID:         a.ID,
			SessionID:  a.SessionID,
			ProviderID: a.ProviderID,
			Title:      a.Title,
			Reason:     a.Reason,
			Command:    a.Command,
			RiskLevel:  a.RiskLevel,
		})
	}
	return out
}

func (b *serverWeixinBackend) DecideApproval(id string, approve bool) (weixinbot.ApprovalRef, bool) {
	item, ok := b.s.authorizedDecision(id, approve)
	if !ok {
		return weixinbot.ApprovalRef{}, false
	}
	return weixinbot.ApprovalRef{
		ID:         item.ID,
		SessionID:  item.SessionID,
		ProviderID: item.ProviderID,
		Title:      item.Title,
		Reason:     item.Reason,
		Command:    item.Command,
		RiskLevel:  item.RiskLevel,
	}, true
}

func (b *serverWeixinBackend) EmitEvent(eventType, sessionID, title string) {
	b.s.emitHubEvent(HubEvent{Type: eventType, SessionID: sessionID, Title: title})
}

// InitWeixinBot initializes the optional local WeChat ClawBot (iLink) channel.
// It makes zero outbound requests unless credentials are already saved locally.
func (s *Server) InitWeixinBot(dataDir string) {
	storePath := ""
	if strings.TrimSpace(dataDir) != "" {
		storePath = filepath.Join(dataDir, "weixin_bot.json")
	}
	mgr := weixinbot.NewManager(storePath, &serverWeixinBackend{s: s})
	s.mu.Lock()
	s.wxBot = mgr
	s.mu.Unlock()
	mgr.StartIfPaired()
}

func (s *Server) StopWeixinBot() {
	s.mu.RLock()
	mgr := s.wxBot
	s.mu.RUnlock()
	if mgr != nil {
		mgr.Stop()
	}
}

func (s *Server) weixinBot() *weixinbot.Manager {
	s.mu.Lock()
	if s.wxBot == nil {
		s.wxBot = weixinbot.NewManager("", &serverWeixinBackend{s: s})
	}
	mgr := s.wxBot
	s.mu.Unlock()
	return mgr
}

func (s *Server) notifyWeixinApproval(item PendingApproval) {
	s.mu.RLock()
	mgr := s.wxBot
	s.mu.RUnlock()
	if mgr == nil {
		return
	}
	go mgr.NotifyApproval(weixinbot.ApprovalRef{
		ID:         item.ID,
		SessionID:  item.SessionID,
		ProviderID: item.ProviderID,
		Title:      item.Title,
		Reason:     item.Reason,
		Command:    item.Command,
		RiskLevel:  item.RiskLevel,
	})
}

func (s *Server) handleLocalWeixinRoute(w http.ResponseWriter, r *http.Request) {
	mgr := s.weixinBot()
	switch {
	case r.URL.Path == "/local/weixin/status" && r.Method == http.MethodGet:
		writePlainJSON(w, http.StatusOK, mgr.Status())
	case r.URL.Path == "/local/weixin/qr" && r.Method == http.MethodPost:
		st, err := mgr.StartQRLogin()
		if err != nil {
			writePlainJSON(w, http.StatusBadGateway, map[string]any{"error": err.Error(), "status": st})
			return
		}
		writePlainJSON(w, http.StatusOK, st)
	case r.URL.Path == "/local/weixin/qr.png" && r.Method == http.MethodGet:
		pngBytes, ok := mgr.QRPNG()
		if !ok {
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Content-Type", "image/png")
		w.Header().Set("Cache-Control", "no-store")
		_, _ = w.Write(pngBytes)
	case r.URL.Path == "/local/weixin/disconnect" && r.Method == http.MethodPost:
		if err := mgr.Disconnect(); err != nil {
			writePlainJSON(w, 500, map[string]string{"error": "本机授权文件清理失败"})
			return
		}
		writePlainJSON(w, http.StatusOK, mgr.Status())
	default:
		http.NotFound(w, r)
	}
}
