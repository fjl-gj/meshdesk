package weixinbot

import (
	"context"
	"crypto/rand"
	"encoding/base32"
	"fmt"
	"strings"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/messaging"
)

func (m *Manager) handleNewSession(previous PersistedState, args []string) string {
	if m.backend == nil {
		return "服务未就绪"
	}
	prov, origin, workdir := "", "", ""
	if len(args) >= 1 && strings.TrimSpace(args[0]) != "" {
		prov = strings.ToLower(strings.TrimSpace(args[0]))
		args = args[1:]
	}
	if len(args) > 0 {
		switch strings.ToLower(args[0]) {
		case "desktop", "桌面端", "桌面":
			origin, args = "desktop", args[1:]
		case "cli":
			origin, args = "cli", args[1:]
		}
		workdir = strings.TrimSpace(strings.Join(args, " "))
	}
	if workdir == "" {
		// Only this explicit creation may inherit the selection that the
		// inbound transaction just disarmed. Recheck its live project scope.
		current, ok := m.resolveSelection(previous)
		if !ok || current.Workdir == "" || !current.CanChat {
			m.clearTarget()
			return "请先从「列表」选择可对话的项目，或发送「新建 codex 项目完整路径」。"
		}
		workdir = current.Workdir
		if prov == "" {
			prov = current.ProviderID
		}
		if prov == current.ProviderID && origin == "" {
			origin = current.OriginForm
		}
	}
	ref, err := messaging.NewSession(m.backend, prov, workdir, "微信新建 · "+prov, origin)
	if err != nil {
		m.clearTarget()
		return fmt.Sprintf("新建会话失败，已暂停转发。%v", err)
	}
	if ref.ProviderID != prov || (origin != "" && ref.OriginForm != origin) {
		m.clearTarget()
		return "新会话来源已变化，请重新选择。"
	}
	return m.selectTarget(ref)
}
func (m *Manager) stop(ctx context.Context, r SessionRef, queue bool) string {
	if r.Access != "" && r.Access != "control" && r.Access != "chat" {
		return "当前会话仅可查看，未执行操作。"
	}
	var stopped bool
	if b, ok := m.backend.(interface {
		StopWeixin(context.Context, SessionRef, bool) bool
	}); ok {
		stopped = b.StopWeixin(ctx, r, queue)
	} else if !queue && r.Access != "chat" {
		stopped = m.backend.StopSession(r.ID)
	}
	if !stopped {
		return "未找到可操作的任务，或任务已变化。请发送「进度」核对。"
	}
	if queue {
		return "已撤回本人排队的消息 · " + sessionProject(r)
	}
	return "已请求停止当前任务，排队消息将继续执行 · " + sessionProject(r) + " · " + r.Title
}

// Codes live only for the current binding. A late delivery may update its
// original ticket but can never reinsert it after revocation or replacement.
type approvalCode struct {
	code, session, provider string
	expires                 time.Time
	delivered               bool
}

type approvalDelivery []*approvalCode

func (d approvalDelivery) markDelivered() {
	for _, ticket := range d {
		ticket.delivered = true
	}
}

func (m *Manager) offerApproval(a ApprovalRef, offered *approvalDelivery) string {
	now := time.Now()
	for id, ticket := range m.aprCodes {
		if !now.Before(ticket.expires) {
			delete(m.aprCodes, id)
		}
	}
	ticket := m.aprCodes[a.ID]
	if ticket == nil || ticket.session != a.SessionID || ticket.provider != a.ProviderID {
		var raw [5]byte
		rand.Read(raw[:])
		ticket = &approvalCode{
			code:    "A" + base32.StdEncoding.EncodeToString(raw[:]),
			session: a.SessionID, provider: a.ProviderID, expires: now.Add(5 * time.Minute),
		}
		m.aprCodes[a.ID] = ticket
	}
	*offered = append(*offered, ticket)
	return ticket.code
}

func (m *Manager) tryHandleApproval(fields []string) (string, bool) {
	if m.backend == nil || len(fields) == 0 {
		return "", false
	}
	cmd := strings.ToLower(fields[0])
	var approve bool
	switch cmd {
	case "y", "yes", "/y", "同意", "批准", "放行":
		approve = true
	case "n", "no", "/n", "拒绝", "取消":
		approve = false
	default:
		return "", false
	}
	aprs := m.scopedApprovals()
	if len(aprs) == 0 {
		return "当前没有待处理的高危审批。", true
	}
	if len(fields) != 2 {
		return "为防误批请带编号回复。发送「审批」查看当前编号。", true
	}
	code := strings.ToUpper(strings.TrimPrefix(fields[1], "#"))
	var target ApprovalRef
	for _, a := range aprs {
		ticket := m.aprCodes[a.ID]
		if ticket == nil || !ticket.delivered || ticket.code != code || !time.Now().Before(ticket.expires) ||
			ticket.session != a.SessionID || ticket.provider != a.ProviderID {
			continue
		}
		if target.ID != "" {
			return "编号有冲突，请在电脑端核对审批。", true
		}
		target = a
	}
	if target.ID == "" {
		return "编号已失效或不属于当前会话，请发「审批」核对。", true
	}
	delete(m.aprCodes, target.ID)
	if _, ok := m.backend.DecideApproval(target.ID, approve); !ok {
		return fmt.Sprintf("审批 #%s 已过期或已处理。", code), true
	}
	if approve {
		return fmt.Sprintf("✅ 已放行审批 #%s（%s）。", code, truncateRunes(target.Reason, 40)), true
	}
	return fmt.Sprintf("🛑 已拒绝审批 #%s（%s）。", code, truncateRunes(target.Reason, 40)), true
}

func (m *Manager) handleSingleTargetPrompt(ctx context.Context, st PersistedState, from, ctxTok string, idx int, prompt string) string {
	ref, ok := m.resolveShortIndex(idx)
	if !ok {
		return "未找到该编号，请先发送「列表」查看可用序号。"
	}
	if kind, arg := messaging.Control(prompt); kind != "" {
		if arg == "" && (kind == "stop" || kind == "queue") {
			if kind == "stop" {
				if ref, ok = m.resolveStopIndex(idx); !ok {
					return "任务已变化，请刷新「列表」后再停止。"
				}
			}
			return m.stop(ctx, ref, kind == "queue")
		}
		return "这条指令未转发，请切到目标会话后操作。"
	}
	return m.executePrompt(ctx, st, from, ctxTok, ref, prompt)
}

func (m *Manager) handleActivePrompt(ctx context.Context, st PersistedState, from, ctxTok, prompt string) string {
	ref, ok := m.active()
	if !ok {
		m.clearTarget()
		return "请先锁定一个会话，消息未转发。\n" + m.handleListSessions("")
	}
	return m.executePrompt(ctx, st, from, ctxTok, ref, prompt)
}

func (m *Manager) executePrompt(ctx context.Context, st PersistedState, from, ctxTok string, ref SessionRef, prompt string) string {
	if ref.Access == "locked" {
		return "项目未授权，消息未转发。请在电脑端「设置 → 服务与目录」授权。"
	}
	if !ref.CanChat {
		return "该会话仅可查看，消息未转发。"
	}
	header := fmt.Sprintf("📍 [%s · %s · %s] · %s\n", m.deviceTag(), ref.ProviderID, truncateRunes(ref.Title, 24), sessionProject(ref))
	if live, ok := m.backend.(LiveBackend); ok {
		queued, err := live.StartTurn(ctx, ref, prompt)
		if err != nil {
			return header + err.Error()
		}
		if queued {
			return header + "已加入该会话的队列，完成后会通知你。"
		}
		return header + "已开始执行。发送「进度」查看状态。"
	}
	if b, ok := m.backend.(interface {
		RunTurn(context.Context, string, string) (string, bool, error)
	}); ok {
		reply, _, err := b.RunTurn(ctx, ref.ID, prompt)
		if err != nil {
			return header + err.Error()
		}
		fr := formatForWeChat(reply)
		m.saveFor(ref, header, fr)
		return header + fr.Summary
	}
	return "服务未就绪"
}

func truncateRunes(s string, max int) string {
	s = strings.TrimSpace(strings.ReplaceAll(s, "\n", " "))
	r := []rune(s)
	if len(r) <= max || max <= 1 {
		return s
	}
	return string(r[:max-1]) + "…"
}
