package weixinbot

import (
	"context"
	"fmt"
	"strings"
)

func (m *Manager) handleNewSession(args []string) string {
	if m.backend == nil {
		return "服务未就绪"
	}
	prov := "codex"
	workdir := ""
	if len(args) >= 1 && strings.TrimSpace(args[0]) != "" {
		prov = strings.ToLower(strings.TrimSpace(args[0]))
	}
	if len(args) >= 2 {
		workdir = strings.TrimSpace(strings.Join(args[1:], " "))
	}
	ref, err := m.backend.CreateSession(prov, workdir, "微信新建 · "+prov)
	if err != nil {
		m.clearTarget()
		return fmt.Sprintf("新建会话失败，已暂停转发。%v", err)
	}
	return m.selectTarget(ref)
}
func (m *Manager) stop(r SessionRef) string {
	if r.Access != "" && r.Access != "control" {
		return "停止任务需要该项目的完全控制权限。"
	}
	if m.backend.StopSession(r.ID) {
		return "已请求停止 " + sessionProject(r) + " · " + r.Title
	}
	return "该会话没有可停止的任务。"
}

func (m *Manager) assignApprovalCode(realID string) string {
	m.mu.Lock()
	defer m.mu.Unlock()
	if c, ok := m.aprCodes[realID]; ok {
		return c
	}
	m.approvalSeq++
	c := fmt.Sprintf("A%d", m.approvalSeq)
	m.aprCodes[realID] = c
	return c
}

func (m *Manager) tryHandleApproval(lower string, fields []string) (string, bool) {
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
	var target ApprovalRef
	if len(fields) >= 2 {
		want := strings.ToUpper(strings.TrimPrefix(strings.TrimSpace(fields[1]), "#"))
		found := false
		for _, a := range aprs {
			code := m.assignApprovalCode(a.ID)
			if strings.EqualFold(code, want) || strings.EqualFold(a.ID, want) {
				target = a
				found = true
				break
			}
		}
		if !found {
			return fmt.Sprintf("未找到审批编号 #%s，请发「状态」核对。", want), true
		}
	} else {
		if len(aprs) > 1 || aprs[0].SessionID != "" {
			var sb strings.Builder
			fmt.Fprintf(&sb, "⚠️ 当前有 %d 条待审批，为防误批请带编号回复：\n", len(aprs))
			for _, a := range aprs {
				code := m.assignApprovalCode(a.ID)
				fmt.Fprintf(&sb, "• #%s [%s] %s\n", code, a.ProviderID, truncateRunes(a.Command, 60))
			}
			sb.WriteString("示例：y A1 或 n A1")
			return sb.String(), true
		}
		target = aprs[0]
	}
	code := m.assignApprovalCode(target.ID)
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
