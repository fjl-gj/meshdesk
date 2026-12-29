package weixinbot

import (
	"context"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/messaging"
)

func (m *Manager) handleInboundMessage(ctx context.Context, msg InboundMsg) {
	m.inboundMu.Lock()
	defer m.inboundMu.Unlock()
	m.routeMu.Lock()
	if ctx.Err() != nil || msg.MessageType != 1 {
		m.routeMu.Unlock()
		return
	}
	st := m.store.Get()
	from := strings.TrimSpace(msg.FromUserID)
	text := extractInboundText(msg)
	if st.BotToken == "" || st.OwnerUserID == "" || from != st.OwnerUserID || text == "" ||
		(msg.MessageID != 0 && slices.Contains(st.RecentIDs, msg.MessageID)) {
		m.routeMu.Unlock()
		return
	}
	ctxTok := strings.TrimSpace(msg.ContextToken)
	m.mu.Lock()
	m.lastMsgAt = time.Now()
	m.mu.Unlock()
	// Consume a switch and disarm its predecessor in one durable update.
	// A crash before the confirmation must never leave the old chat armed.
	_, _, disarm := selectionCommand(text)
	if disarm {
		m.suspendTarget()
	}
	err := m.store.recordInbound(msg.MessageID, ctxTok, disarm)
	var reply string
	var chosen SessionRef
	var offered approvalDelivery
	before := m.version
	if err != nil {
		reply = "本机状态保存失败，指令未执行。"
		if disarm {
			reply += "已暂停转发，请重新选择会话。"
		}
	} else {
		m.selection = &chosen
		reply = m.routeCommand(ctx, st, from, ctxTok, text, &offered)
		m.selection = nil
	}
	version := m.version
	list := before != version
	if list {
		// A failed or partial page must invalidate *both* numbering schemes.
		m.shortMap = nil
	}
	m.routeMu.Unlock()
	delivered := strings.TrimSpace(reply) != "" && m.send(ctx, st, ctxTok, reply)
	if err != nil {
		m.store.flushInbound()
	}
	if !list && chosen.ID == "" && len(offered) == 0 {
		return
	}
	m.routeMu.Lock()
	defer m.routeMu.Unlock()
	if ctx.Err() != nil || m.version != version {
		return
	}
	if delivered {
		offered.markDelivered()
	}
	if list {
		if delivered {
			m.shortMap = m.allRefs
		} else {
			m.allRefs, m.listMode, m.page = nil, false, 0
		}
	}
	if delivered && chosen.ID != "" {
		if ref, ok := m.fresh(chosen); ok && ref.Access == chosen.Access && ref.Workdir == chosen.Workdir && ref.ProviderID == chosen.ProviderID {
			m.selectTarget(ref)
		}
	}
}
func (m *Manager) send(ctx context.Context, st PersistedState, token, text string) bool {
	m.sendMu.Lock()
	defer m.sendMu.Unlock()
	if ctx.Err() != nil || st.OwnerUserID == "" || st.BotToken == "" {
		return false
	}
	sendCtx, cancel := context.WithTimeout(ctx, 12*time.Second)
	defer cancel()
	if err := m.currentClient().SendTextSplit(sendCtx, st.BaseURL, st.BotToken, st.OwnerUserID, token, text); err != nil {
		if ctx.Err() != nil {
			return false
		}
		m.mu.Lock()
		m.lastErr = "微信消息发送失败"
		m.mu.Unlock()
		return false
	}
	return true
}

func extractInboundText(msg InboundMsg) string {
	var parts []string
	for _, it := range msg.ItemList {
		if it.Type == 1 && it.TextItem != nil {
			if t := strings.TrimSpace(it.TextItem.Text); t != "" {
				parts = append(parts, t)
			}
		}
	}
	return strings.TrimSpace(strings.Join(parts, "\n"))
}

func selectionCommand(text string) (index string, create, matched bool) {
	fields := strings.Fields(text)
	if len(fields) == 0 {
		return "", false, false
	}
	cmd := strings.ToLower(fields[0])
	if cmd == "/new" || cmd == "new" || cmd == "新建" {
		return "", true, true
	}
	lower := strings.ToLower(strings.TrimSpace(text))
	for _, prefix := range []string{"切换", "切", "查看", "/use", "use"} {
		if !strings.HasPrefix(lower, prefix) {
			continue
		}
		arg := messaging.IndexArg(strings.TrimPrefix(lower, prefix))
		numberLike := strings.IndexAny(arg, "#0123456789") == 0 ||
			(arg != "" && strings.Trim(arg, "零〇一二三四五六七八九十百两") == "")
		return arg, false, cmd == prefix || prefix == "切换" || numberLike
	}
	return "", false, false
}

func (m *Manager) routeCommand(ctx context.Context, st PersistedState, from, ctxTok, text string, offered *approvalDelivery) string {
	lower := strings.ToLower(strings.TrimSpace(text))
	fields := strings.Fields(text)
	if len(fields) == 0 {
		return ""
	}
	cmd := strings.ToLower(fields[0])

	if lower == "help" || lower == "/help" || lower == "帮助" || lower == "菜单" || lower == "/menu" {
		return m.formatHelp()
	}
	if cmd == "/ls" || cmd == "ls" || cmd == "/list" || cmd == "/search" || cmd == "列表" || cmd == "会话" || cmd == "搜索" {
		return m.handleListSessions(strings.Join(fields[1:], " "))
	}
	switch lower {
	case "运行中", "正在运行", "/running":
		return m.handleListSessions("运行中")
	case "下一页", "/next":
		if m.listMode {
			return m.listPage(1)
		}
	case "上一页":
		return m.listPage(-1)
	case "审批", "待审批", "/pending":
		return m.approvalStatus(offered)
	case "订阅", "开启通知", "取消订阅", "关闭通知", "/subscribe", "/unsubscribe":
		return m.subscribeProject(lower == "订阅" || lower == "开启通知" || lower == "/subscribe")
	case "最近回复", "最近一次回复", "最后回复":
		return m.history(1, true)
	}
	if cmd == "历史" || cmd == "/history" {
		n := 5
		if len(fields) > 1 {
			n, _ = strconv.Atoi(fields[1])
		}
		if n < 1 || n > 10 {
			return "请输入「历史 1」到「历史 10」。"
		}
		return m.history(n, false)
	}
	if cmd == "/status" || cmd == "status" || cmd == "状态" {
		return m.handleStatus(offered)
	}
	switch kind, arg := messaging.Control(text); kind {
	case "progress", "running":
		return m.progress(kind == "running")
	case "invalid":
		return "未执行。使用「停止」停止当前任务，或「清空队列」撤回本人排队的消息。"
	case "stop", "queue":
		if arg != "" {
			idx, _ := strconv.Atoi(arg)
			r, ok := m.resolveStopIndex(idx)
			if !ok {
				return "请先发「列表」核对编号。"
			}
			return m.stop(ctx, r, false)
		}
		r, ok := m.active()
		if !ok {
			return "未选择会话，请先发「列表」。"
		}
		return m.stop(ctx, r, kind == "queue")
	}
	// Parse compact and spaced switches before falling through to the agent.
	// A failed switch must not leave the previous recipient armed.
	if arg, create, matched := selectionCommand(text); matched {
		if create {
			return m.handleNewSession(st, fields[1:])
		}
		return m.handleUseSession(arg)
	}
	if lower == "全文" || lower == "详情" || lower == "/full" || lower == "下一页" || lower == "继续" || lower == "/more" || lower == "/next" || cmd == "代码" || cmd == "/code" {
		if !m.canReadReply() {
			return "当前会话没有可展开的回复，请发送「最近回复」。"
		}
		m.listMode = false
	}
	if lower == "全文" || lower == "/full" || lower == "详情" {
		return m.handleViewFull(true)
	}
	if lower == "下一页" || lower == "继续" || lower == "/more" || lower == "/next" {
		return m.handleViewFull(false)
	}
	if cmd == "代码" || cmd == "/code" {
		return m.handleViewCode(fields[1:])
	}
	if out, handled := m.tryHandleApproval(fields); handled {
		return out
	}
	if strings.HasPrefix(fields[0], "#") && len(fields[0]) > 1 {
		if idx, err := strconv.Atoi(fields[0][1:]); err == nil && idx >= 1 {
			prompt := strings.TrimSpace(strings.TrimPrefix(text, fields[0]))
			if prompt == "" {
				return "请在编号后输入指令，例如：#2 帮我总结当前报错"
			}
			return m.handleSingleTargetPrompt(ctx, st, from, ctxTok, idx, prompt)
		}
	}
	if strings.HasPrefix(cmd, "#") || strings.HasPrefix(cmd, "＃") {
		return "指定会话的格式为「#编号 内容」，本次未转发。"
	}
	if cmd == "发送" || cmd == "/send" {
		if len(fields) < 2 {
			return "请在「发送」后输入内容。"
		}
		text = strings.TrimSpace(strings.TrimPrefix(text, fields[0]))
	} else if strings.HasPrefix(cmd, "/") {
		return "未知指令，请发「帮助」。发送普通文字请用「发送 内容」。"
	}
	return m.handleActivePrompt(ctx, st, from, ctxTok, text)
}
