package weixinbot

import (
	"context"
	"fmt"
	"slices"
	"strings"
	"time"
)

func (m *Manager) progress(all bool) string {
	if !all {
		ref, ok := m.active()
		if !ok || ref.Access == "locked" {
			return "请先从「列表」选择已授权会话。"
		}
		return fmt.Sprintf("📍 %s · %s\n%s · %s\n%s · 排队 %d 条", m.deviceTag(), sessionProject(ref), sessionLabel(ref), truncateRunes(ref.Title, 50), stateLabel(ref), ref.Queue)
	}
	rows := m.backend.ListSessions()
	var sb strings.Builder
	var busy, waiting, pending, shown int
	for _, r := range rows {
		if r.Access == "hidden" || r.Access == "locked" {
			continue
		}
		if r.Running {
			busy++
		}
		waiting += r.Queue
		if r.Pending {
			pending++
		}
		if r.Running || r.Queue > 0 || r.Pending || r.Outcome != "" {
			if shown == 10 {
				sb.WriteString("\n仅展示前 10 条，发「运行中」或「搜索 项目名」查看其他会话。")
			}
			shown++
			if shown > 10 {
				continue
			}
			fmt.Fprintf(&sb, "\n%s · %s · %s", sessionProject(r), truncateRunes(r.Title, 20), stateLabel(r))
		}
	}
	return fmt.Sprintf("🖥 %s · 全部进度\n运行中 %d · 排队 %d · 待审批会话 %d%s", m.deviceTag(), busy, waiting, pending, sb.String())
}
func (m *Manager) handleStatus(offered *approvalDelivery) string {
	if m.backend == nil {
		return "服务未就绪"
	}
	return m.progress(false) + "\n" + m.approvalStatus(offered)
}
func (m *Manager) scopedApprovals() []ApprovalRef {
	all := m.backend.ListApprovals()
	id := m.store.Get().ActiveSessionID
	var provider string
	_, live := m.backend.(LiveBackend)
	if live {
		target, ok := m.active()
		if !ok || target.Access != "control" {
			return nil
		}
		id, provider = target.ID, target.ProviderID
	}
	out := make([]ApprovalRef, 0, len(all))
	for _, a := range all {
		if live && a.ProviderID != "" && a.ProviderID != provider {
			continue
		}
		if (!live && a.SessionID == "") || (id != "" && a.SessionID == id && !m.suspended) {
			out = append(out, a)
		}
	}
	return out
}
func (m *Manager) approvalStatus(offered *approvalDelivery) string {
	var sb strings.Builder
	for _, a := range m.scopedApprovals() {
		code := m.offerApproval(a, offered)
		fmt.Fprintf(&sb, "#%s · %s · %s\n%s\n", code, a.ProviderID, truncateRunes(a.Title, 24), truncateRunes(a.Reason, 60))
	}
	if sb.Len() == 0 {
		return "当前会话暂无待审批。发送「全部进度」查看其他会话。"
	}
	return "当前会话待审批\n" + sb.String() + "回复「y 编号」放行或「n 编号」拒绝"
}
func (m *Manager) NotifyApproval(a ApprovalRef) {
	m.routeMu.Lock()
	ref, ok := m.active()
	st := m.store.Get()
	ctx := m.binding
	if !ok || ref.ID != a.SessionID || (a.ProviderID != "" && ref.ProviderID != a.ProviderID) ||
		ref.Access != "control" || ctx == nil || st.LastContextToken == "" {
		m.routeMu.Unlock()
		return
	}
	var offered approvalDelivery
	code := m.offerApproval(a, &offered)
	m.routeMu.Unlock()
	msg := fmt.Sprintf("⚠️ %s · %s · %s\n审批 #%s · %s\n%s\n回复「y %s」放行或「n %s」拒绝", m.deviceTag(), sessionProject(ref), ref.Title, code, truncateRunes(a.Reason, 80), truncateRunes(a.Command, 180), code, code)
	if m.send(ctx, st, st.LastContextToken, msg) {
		m.routeMu.Lock()
		offered.markDelivered()
		m.routeMu.Unlock()
	}
}
func (m *Manager) history(count int, last bool) string {
	r, ok := m.active()
	live, can := m.backend.(LiveBackend)
	if !ok || !can || r.Access == "locked" {
		return "请先选择已授权的会话。"
	}
	raw, err := live.History(r, count, last)
	if err != nil {
		return err.Error()
	}
	if raw == "" {
		return "当前会话暂无记录。"
	}
	fr := formatForWeChat(raw)
	header := "📖 " + sessionProject(r) + " · " + truncateRunes(r.Title, 32) + "\n"
	m.saveFor(r, header, fr)
	return header + summary(fr)
}
func summary(fr formattedReply) string {
	if fr.Truncated || fr.FoldedCodes > 0 {
		return fr.Summary + "\n发送「全文」展开 · 「代码」查看代码块"
	}
	return fr.Summary
}
func (m *Manager) saveFor(r SessionRef, header string, fr formattedReply) {
	arc := &replyArchive{Header: header, Pages: paginateText(fr.CleanFull, wxPageMaxRunes), CodeBlocks: fr.CodeBlocks, NextPage: 1}
	m.mu.Lock()
	defer m.mu.Unlock()
	if len(m.replies) >= 16 {
		for id := range m.replies {
			if m.replies[id] != m.lastReply {
				delete(m.replies, id)
				break
			}
		}
	}
	m.replies[archiveKey(r)] = arc
	if st := m.store.Get(); st.ActiveSessionID == r.ID && (st.ActiveWorkdir == "" || r.Workdir == st.ActiveWorkdir) && (st.ActiveProvider == "" || r.ProviderID == st.ActiveProvider) {
		m.lastReply = arc
		m.replyID = r.ID
		m.listMode = false
	}
}
func (m *Manager) canReadReply() bool {
	r, ok := m.active()
	return ok && r.Access != "locked" && m.replyID == r.ID && m.lastReply != nil
}
func (m *Manager) subscribeProject(enable bool) string {
	ref, ok := m.active()
	if !ok || ref.Workdir == "" || ref.Access == "locked" {
		return "请先选择已授权的项目会话。"
	}
	err := m.store.Update(func(st *PersistedState) {
		next := []string{}
		for _, d := range st.Subscriptions {
			if d != ref.Workdir {
				next = append(next, d)
			}
		}
		if enable {
			next = append(next, ref.Workdir)
		}
		st.Subscriptions = next
	})
	if err != nil {
		return "订阅保存失败，请重试。"
	}
	if enable {
		return "已订阅 " + sessionProject(ref) + " 的完成和异常通知。"
	}
	return "已取消 " + sessionProject(ref) + " 的项目通知。"
}

// Capture the binding at dispatch, not completion. A replacement owner must
// never receive a previous owner's delayed turn.
func (m *Manager) Binding() context.Context {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.binding
}
func (m *Manager) NotifyResult(ctx context.Context, ref SessionRef, own bool, outcome, reply string, elapsed time.Duration) {
	if ctx == nil || ctx.Err() != nil {
		return
	}
	m.routeMu.Lock()
	st := m.store.Get()
	if ctx != m.binding || ctx.Err() != nil || st.LastContextToken == "" || (!own && !slices.Contains(st.Subscriptions, ref.Workdir)) {
		m.routeMu.Unlock()
		return
	}
	current, ok := m.fresh(ref)
	if !ok || current.Access == "locked" {
		m.routeMu.Unlock()
		return
	}
	active, selected := m.active()
	label := map[string]string{"succeeded": "✅ 已完成", "cancelled": "已停止", "failed": "❌ 执行失败", "rejected": "审批未通过"}[outcome]
	msg := fmt.Sprintf("%s · %s · %s\n%s · %s · %s", label, m.deviceTag(), sessionProject(current), sessionLabel(current), truncateRunes(current.Title, 36), elapsed.Round(time.Second))
	if own && reply != "" && outcome == "succeeded" {
		fr := formatForWeChat(reply)
		m.saveFor(current, msg+"\n", fr)
		msg += "\n" + summary(fr)
	} else if outcome == "failed" {
		msg += "\n请在电脑端查看错误详情。"
	}
	if !selected || archiveKey(active) != archiveKey(current) {
		msg += "\n该任务不在当前会话，回复前请先切换。"
	}
	m.routeMu.Unlock()
	m.send(ctx, st, st.LastContextToken, msg)
}
