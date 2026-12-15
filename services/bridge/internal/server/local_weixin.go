package server

import (
	"context"
	"fmt"
	"net/http"
	"path/filepath"
	"strings"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/security"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/weixinbot"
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
	sums := b.s.listMergedSessions()
	out := make([]weixinbot.SessionRef, 0, len(sums))
	for _, sum := range sums {
		provLbl := sum.ProviderID
		canChat := false
		if b.s.registry != nil {
			if p, ok := b.s.registry.Get(sum.ProviderID); ok {
				info := p.Info()
				if lbl := strings.TrimSpace(info.Name); lbl != "" {
					provLbl = lbl
				}
				canChat = info.Available
			}
		}
		out = append(out, weixinbot.SessionRef{
			ID:          sum.ID,
			ProviderID:  sum.ProviderID,
			ProviderLbl: provLbl,
			ProjectName: sum.ProjectName,
			Workdir:     sum.Workdir,
			Title:       sum.Title,
			OriginForm:  sum.OriginForm,
			CanChat:     canChat,
			Running:     sum.Running,
		})
	}
	return out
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
	dir := strings.TrimSpace(workdir)
	if dir == "" && len(b.s.allowedDirs) > 0 {
		dir = b.s.allowedDirs[0]
	}
	safeDir, err := security.ValidateWorkdir(dir, b.s.allowedDirs)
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
		CanChat:     true,
	}, nil
}

func (b *serverWeixinBackend) RunTurn(ctx context.Context, sessionID, prompt string) (string, bool, error) {
	sess, ok := b.s.loadAnySession(sessionID)
	if !ok {
		return "", false, fmt.Errorf("未找到会话 %s", sessionID)
	}
	prov, ok := b.s.registry.Get(sess.ProviderID)
	if !ok {
		return "", false, fmt.Errorf("未注册智能体 %s", sess.ProviderID)
	}
	workdir := sess.Workdir
	if strings.TrimSpace(workdir) == "" && len(b.s.allowedDirs) > 0 {
		workdir = b.s.allowedDirs[0]
	}
	safeDir, err := security.ValidateWorkdir(workdir, b.s.allowedDirs)
	if err != nil {
		return "", false, err
	}
	run, queued, _ := b.s.dispatchOrEnqueueTurn(sessionID, sess, prov, safeDir, prompt, sess.Model, "", "weixin")
	if queued || run == nil {
		return "", true, nil
	}
	replay, ch, done := run.subscribe()
	defer run.unsubscribe(ch)

	var sb strings.Builder
	var lastErr string
	consume := func(ev provider.StreamEvent) bool {
		switch ev.Type {
		case "delta", "text":
			sb.WriteString(ev.Text)
		case "error":
			lastErr = strings.TrimSpace(ev.Text)
			return true
		case "done":
			if sb.Len() == 0 && strings.TrimSpace(ev.Text) != "" {
				sb.WriteString(ev.Text)
			}
			return true
		}
		return false
	}
	for _, ev := range replay {
		if consume(ev) {
			if lastErr != "" && sb.Len() == 0 {
				return "", false, fmt.Errorf("%s", lastErr)
			}
			return sb.String(), false, nil
		}
	}
	if done {
		if lastErr != "" && sb.Len() == 0 {
			return "", false, fmt.Errorf("%s", lastErr)
		}
		return sb.String(), false, nil
	}
	for {
		select {
		case <-ctx.Done():
			return sb.String(), false, ctx.Err()
		case ev, ok := <-ch:
			if !ok || consume(ev) {
				if lastErr != "" && sb.Len() == 0 {
					return "", false, fmt.Errorf("%s", lastErr)
				}
				return sb.String(), false, nil
			}
		}
	}
}

func (b *serverWeixinBackend) StopSession(sessionID string) bool {
	remoteID := ""
	if sess, ok := b.s.loadAnySession(sessionID); ok {
		remoteID = sess.RemoteSessionID
	}
	if run := b.s.getRun(sessionID, remoteID); run != nil && run.cancel != nil {
		run.cancel()
		return true
	}
	return false
}

func (b *serverWeixinBackend) ListApprovals() []weixinbot.ApprovalRef {
	items := b.s.listPendingApprovals()
	out := make([]weixinbot.ApprovalRef, 0, len(items))
	for _, a := range items {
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
	item, ok := b.s.decideApproval(id, approve)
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
		_ = mgr.Disconnect()
		writePlainJSON(w, http.StatusOK, mgr.Status())
	default:
		http.NotFound(w, r)
	}
}
