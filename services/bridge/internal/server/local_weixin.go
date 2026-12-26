package server

import (
	"context"
	"fmt"
	"net/http"
	"path/filepath"
	"strings"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/weixinbot"
)

func (b *chatBackend) StartTurn(ctx context.Context, ref weixinbot.SessionRef, prompt string) (bool, error) {
	if ctx.Err() != nil {
		return false, ctx.Err()
	}
	sess, ok := b.s.loadAnySession(ref.ID)
	if !ok || sess.ProviderID != ref.ProviderID || pathKey(sess.Workdir) != pathKey(ref.Workdir) || (ref.OriginForm != "" && ref.OriginForm != sess.OriginForm) {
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
	if ref.Access == "chat" {
		sess.ProjectAccess = "chat"
	}
	run, queued, _ := b.s.dispatchOrEnqueueTurn(ref.ID, sess, prov, dir, prompt, sess.Model, "", "weixin", ctx)
	if run == nil && !queued {
		return false, fmt.Errorf("会话已删除或工作区正在恢复快照，请刷新后重试")
	}
	return queued, nil
}
func (b *chatBackend) StopSession(sessionID string) bool {
	if b.s.sessionLevel(sessionID) < control {
		return false
	}
	remoteID := ""
	if sess, ok := b.s.loadAnySession(sessionID); ok {
		remoteID = runAlias(sess.ProviderID, sess.Workdir, sess.RemoteSessionID, sess.OriginForm)
	}
	if run := b.s.getRun(sessionID, remoteID); run != nil && run.cancel != nil {
		b.s.requestStop(run)
		return true
	}
	return false
}

func (b *chatBackend) ListApprovals() []weixinbot.ApprovalRef {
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

func (b *chatBackend) DecideApproval(id string, approve bool) (weixinbot.ApprovalRef, bool) {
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

func (b *chatBackend) EmitEvent(eventType, sessionID, title string) {
	b.s.emitHubEvent(HubEvent{Type: eventType, SessionID: sessionID, Title: title})
}

// InitWeixinBot initializes the optional local WeChat ClawBot (iLink) channel.
// It makes zero outbound requests unless credentials are already saved locally.
func (s *Server) InitWeixinBot(dataDir string) {
	storePath := ""
	if strings.TrimSpace(dataDir) != "" {
		storePath = filepath.Join(dataDir, "weixin_bot.json")
	}
	mgr := weixinbot.NewManager(storePath, &chatBackend{s: s})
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
		s.wxBot = weixinbot.NewManager("", &chatBackend{s: s})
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
