package server

import (
	"fmt"
	"path/filepath"
	"strings"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/discovery"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/messaging"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/store"
)

type chatBackend struct {
	s *Server
}

func (b *chatBackend) DeviceName() string {
	b.s.mu.RLock()
	defer b.s.mu.RUnlock()
	return b.s.deviceName
}

func (b *chatBackend) ListSessions() []messaging.Session {
	sums := b.s.visibleSessions(b.s.listMergedSessions())
	out := make([]messaging.Session, 0, len(sums))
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
func (b *chatBackend) project(sum discovery.SessionSummary, info provider.ProviderInfo) messaging.Session {
	queue := 0
	if sum.ProjectAccess != "locked" {
		queue = len(b.s.listQueue(sum.ID))
	}
	return messaging.Session{ID: sum.ID, RunID: sum.RunID, ProviderID: sum.ProviderID, ProviderLbl: info.Name, ProjectName: sum.ProjectName, Workdir: sum.Workdir, Title: sum.Title,
		OriginForm: sum.OriginForm, CanChat: info.Available && parseAccess(sum.ProjectAccess) >= chat, Access: sum.ProjectAccess,
		Running: sum.Running, Queue: queue, Pending: sum.HasPendingApproval, Outcome: sum.Outcome, UpdatedAt: sum.UpdatedAt}
}
func (b *chatBackend) ResolveSession(id string) (messaging.Session, bool) {
	d, ok := b.s.loadAnySession(id)
	if !ok {
		return messaging.Session{}, false
	}
	rows := b.s.visibleSessions([]discovery.SessionSummary{d.SessionSummary})
	if len(rows) == 0 {
		return messaging.Session{}, false
	}
	row := rows[0]
	var info provider.ProviderInfo
	if p, ok := b.s.registry.Get(row.ProviderID); ok {
		info = p.Info()
	}
	if row.ProjectAccess != "locked" {
		if run := b.s.getRun(row.ID, runAlias(row.ProviderID, row.Workdir, row.RemoteSessionID, row.OriginForm)); run != nil {
			row.RunID, row.Running = run.runID, true
		}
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

func (b *chatBackend) ListProviders() []string {
	if b.s.registry == nil {
		return nil
	}
	var out []string
	for _, info := range b.s.registry.ListEnabledInfo() {
		if info.Available {
			out = append(out, info.ID)
		}
	}
	return out
}

func (b *chatBackend) CreateSession(providerID, workdir, title string) (messaging.Session, error) {
	return b.CreateSessionWithOrigin(providerID, workdir, title, "")
}

func (b *chatBackend) ProviderOrigins() map[string][]string {
	out := make(map[string][]string)
	for _, info := range b.s.registry.ListEnabledInfo() {
		if !info.Available {
			continue
		}
		if info.HasDesktop {
			out[info.ID] = append(out[info.ID], "desktop")
		}
		if info.HasCLI {
			out[info.ID] = append(out[info.ID], "cli")
		}
	}
	return out
}

func (s *Server) sessionOrigin(providerID, requested string) (string, error) {
	p, ok := s.registry.Get(providerID)
	if !ok {
		return "", fmt.Errorf("未知智能体 %q", providerID)
	}
	return provider.SessionOrigin(p.Info(), requested)
}

func (b *chatBackend) CreateSessionWithOrigin(providerID, workdir, title, requested string) (messaging.Session, error) {
	if b.s.registry == nil {
		return messaging.Session{}, fmt.Errorf("provider registry unavailable")
	}
	p, ok := b.s.registry.Get(providerID)
	if !ok {
		return messaging.Session{}, fmt.Errorf("未知智能体 %q（可用：%s）", providerID, strings.Join(b.ListProviders(), ", "))
	}
	info := p.Info()
	if !info.Available {
		return messaging.Session{}, fmt.Errorf("智能体 %s 尚未在本机就绪", info.Name)
	}
	origin, err := provider.SessionOrigin(info, requested)
	if err != nil {
		return messaging.Session{}, err
	}
	safeDir, err := b.s.newSessionDir(workdir, chat)
	if err != nil {
		return messaging.Session{}, err
	}
	sess, err := b.s.store.CreateSession(providerID, strings.TrimSpace(title), safeDir, "", store.SessionOptions{OriginForm: origin})
	if err != nil {
		return messaging.Session{}, fmt.Errorf("会话未保存，请检查电脑端存储")
	}
	b.s.invalidateSessionsCache()
	b.s.emitHubEvent(HubEvent{Type: "session_created", SessionID: sess.ID, Title: sess.Title})
	return messaging.Session{
		ID:          sess.ID,
		ProviderID:  sess.ProviderID,
		ProviderLbl: info.Name,
		OriginForm:  sess.OriginForm,
		ProjectName: filepath.Base(safeDir),
		Workdir:     safeDir,
		Title:       sess.Title,
		CanChat:     true, Access: b.s.sessionLevel(sess.ID).String(),
	}, nil
}

func (b *chatBackend) History(ref messaging.Session, n int, last bool) (string, error) {
	d, ok := b.s.loadAnySession(ref.ID)
	if !ok || d.ProviderID != ref.ProviderID || pathKey(d.Workdir) != pathKey(ref.Workdir) || (ref.OriginForm != "" && d.OriginForm != ref.OriginForm) {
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

func (s *Server) notifyChatResult(run *detachedRun, sess *discovery.SessionDetail) {
	s.mu.RLock()
	wx := s.wxBot
	s.mu.RUnlock()
	run.mu.Lock()
	reply, outcome := run.answer, run.outcome
	run.mu.Unlock()
	if wx != nil && run.notify != nil {
		ref := messaging.Session{ID: run.id, Workdir: sess.Workdir, ProviderID: sess.ProviderID, OriginForm: sess.OriginForm}
		go wx.NotifyResult(run.notify, ref, run.source == "weixin", outcome, reply, time.Since(run.started))
	}
	if run.tg != nil {
		if !run.tg.Own() {
			reply = ""
		}
		go s.tgBot.Notify(run.tg, run.runID, run.source, outcome, reply)
	}
}
