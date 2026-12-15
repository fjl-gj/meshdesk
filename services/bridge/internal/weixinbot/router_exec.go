package weixinbot

import (
	"context"
	"fmt"
	"strings"
	"time"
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
		return fmt.Sprintf("新建会话失败：%v", err)
	}
	_ = m.store.Update(func(s *PersistedState) {
		s.ActiveSessionID = ref.ID
		s.ActiveProvider = ref.ProviderID
		s.ActiveTitle = ref.Title
		s.ActiveWorkdir = ref.Workdir
	})
	return fmt.Sprintf("📍 已新建并锁定 [%s · %s]\n目录：%s\n现在直接发送需求即可开始执行。",
		m.deviceTag(), ref.ProviderID, ref.Workdir)
}

func (m *Manager) handleStatus() string {
	if m.backend == nil {
		return "服务未就绪"
	}
	st := m.store.Get()
	provs := m.backend.ListProviders()
	aprs := m.backend.ListApprovals()
	var sb strings.Builder
	fmt.Fprintf(&sb, "🖥️ [%s] 运行状态\n", m.deviceTag())
	if len(provs) > 0 {
		fmt.Fprintf(&sb, "• 可用智能体：%s\n", strings.Join(provs, " / "))
	}
	if st.ActiveSessionID != "" {
		fmt.Fprintf(&sb, "• 当前锁定：%s｜%s\n", st.ActiveProvider, truncateRunes(st.ActiveTitle, 28))
	} else {
		sb.WriteString("• 当前锁定：未选择（发送「列表」选择）\n")
	}
	if len(aprs) > 0 {
		fmt.Fprintf(&sb, "• ⚠️ 待审批（%d 条）：\n", len(aprs))
		for _, a := range aprs {
			code := m.assignApprovalCode(a.ID)
			fmt.Fprintf(&sb, "  #%s [%s] %s\n", code, a.ProviderID, truncateRunes(a.Reason, 40))
		}
		sb.WriteString("  回复「y 编号」放行 /「n 编号」拒绝")
	} else {
		sb.WriteString("• 待审批：无")
	}
	return sb.String()
}

func (m *Manager) handleStop(st PersistedState) string {
	if m.backend == nil || st.ActiveSessionID == "" {
		return "当前未锁定会话，无需停止。"
	}
	if m.backend.StopSession(st.ActiveSessionID) {
		return fmt.Sprintf("⏹️ 已中断当前会话任务 [%s]。", truncateRunes(st.ActiveTitle, 28))
	}
	return "当前锁定会话没有正在执行的任务。"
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
	aprs := m.backend.ListApprovals()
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
		if len(aprs) > 1 {
			var sb strings.Builder
			fmt.Fprintf(&sb, "⚠️ 当前有 %d 条并发待审批，为防误批请带编号回复：\n", len(aprs))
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
	if st.ActiveSessionID == "" {
		return "⚠️ 为防发错项目，请先锁定一个会话：\n\n" + m.handleListSessions("")
	}
	ref := SessionRef{
		ID:         st.ActiveSessionID,
		ProviderID: st.ActiveProvider,
		Title:      st.ActiveTitle,
		Workdir:    st.ActiveWorkdir,
		CanChat:    true,
	}
	return m.executePrompt(ctx, st, from, ctxTok, ref, prompt)
}

func (m *Manager) executePrompt(ctx context.Context, st PersistedState, from, ctxTok string, ref SessionRef, prompt string) string {
	if m.backend == nil {
		return "服务未就绪"
	}
	m.client.SendTyping(ctx, st.BaseURL, st.BotToken, from, ctxTok)
	doneCh := make(chan struct{})
	go func() {
		select {
		case <-doneCh:
		case <-ctx.Done():
		case <-time.After(15 * time.Second):
			notice := fmt.Sprintf("⏳ [%s · %s] 正在思考与执行中，请稍候（发「停止」可中断）…", m.deviceTag(), ref.ProviderID)
			_ = m.client.SendMessage(ctx, st.BaseURL, st.BotToken, from, ctxTok, notice)
		}
	}()
	reply, queued, err := m.backend.RunTurn(ctx, ref.ID, prompt)
	close(doneCh)
	header := fmt.Sprintf("📍 [%s · %s · %s]\n", m.deviceTag(), ref.ProviderID, truncateRunes(ref.Title, 24))
	if err != nil {
		return header + fmt.Sprintf("❌ 执行失败：%v", err)
	}
	if queued {
		return header + "⏳ 当前会话有任务运行中，已自动加入排队，完成后可在 MeshDesk Go 或发「状态」查看。"
	}
	fr := formatForWeChat(reply)
	m.saveReplyArchive(header, fr)
	out := header + fr.Summary
	if fr.Truncated || fr.FoldedCodes > 0 {
		codeHint := ""
		if len(fr.CodeBlocks) > 0 {
			codeHint = fmt.Sprintf("（含 %d 段代码）｜回「代码」提取代码", len(fr.CodeBlocks))
		}
		out += fmt.Sprintf("\n\n📄 完整内容共 %d 字%s｜回「全文」分页细看 · 完整 Diff 请看 MeshDesk Go", fr.RawLen, codeHint)
	}
	return out
}

func truncateRunes(s string, max int) string {
	s = strings.TrimSpace(strings.ReplaceAll(s, "\n", " "))
	r := []rune(s)
	if len(r) <= max || max <= 1 {
		return s
	}
	return string(r[:max-1]) + "…"
}
