package weixinbot

import (
	"context"
	"strconv"
	"strings"
	"time"
)

func (m *Manager) handleInboundMessage(ctx context.Context, msg InboundMsg) {
	m.routeMu.Lock()
	if ctx.Err() != nil || msg.MessageType != 1 {
		m.routeMu.Unlock()
		return
	}
	st := m.store.Get()
	from := strings.TrimSpace(msg.FromUserID)
	text := extractInboundText(msg)
	if st.BotToken == "" || st.OwnerUserID == "" || from != st.OwnerUserID || text == "" ||
		(msg.MessageID != 0 && m.isDuplicate(msg.MessageID)) {
		m.routeMu.Unlock()
		return
	}
	ctxTok := strings.TrimSpace(msg.ContextToken)
	m.mu.Lock()
	m.lastMsgAt = time.Now()
	recent := append([]int64(nil), m.seenOrder...)
	m.mu.Unlock()
	err := m.store.Update(func(s *PersistedState) {
		if ctxTok != "" {
			s.LastContextToken = ctxTok
		}
		s.RecentIDs = recent
	})
	var reply string
	if err != nil {
		reply = "本机状态保存失败，指令未执行。"
	} else {
		reply = m.routeCommand(ctx, st, from, ctxTok, text)
	}
	m.routeMu.Unlock()
	if strings.TrimSpace(reply) != "" {
		m.send(ctx, st, ctxTok, reply)
	}
}
func (m *Manager) send(ctx context.Context, st PersistedState, token, text string) {
	m.sendMu.Lock()
	defer m.sendMu.Unlock()
	if ctx.Err() != nil || st.OwnerUserID == "" || st.BotToken == "" {
		return
	}
	sendCtx, cancel := context.WithTimeout(ctx, 12*time.Second)
	defer cancel()
	if err := m.currentClient().SendTextSplit(sendCtx, st.BaseURL, st.BotToken, st.OwnerUserID, token, text); err != nil && ctx.Err() == nil {
		m.mu.Lock()
		m.lastErr = "微信消息发送失败"
		m.mu.Unlock()
	}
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

func (m *Manager) isDuplicate(id int64) bool {
	m.mu.Lock()
	defer m.mu.Unlock()
	if _, ok := m.seenSet[id]; ok {
		return true
	}
	m.seenSet[id] = struct{}{}
	m.seenOrder = append(m.seenOrder, id)
	if len(m.seenOrder) > maxSeenMsgIDs {
		old := m.seenOrder[0]
		m.seenOrder = m.seenOrder[1:]
		delete(m.seenSet, old)
	}
	return false
}

func (m *Manager) routeCommand(ctx context.Context, st PersistedState, from, ctxTok, text string) string {
	lower := strings.ToLower(strings.TrimSpace(text))
	fields := strings.Fields(text)
	if len(fields) == 0 {
		return ""
	}
	cmd := strings.ToLower(fields[0])

	if lower == "help" || lower == "/help" || lower == "帮助" || lower == "菜单" {
		return m.formatHelp()
	}
	if cmd == "/ls" || cmd == "ls" || cmd == "列表" || cmd == "会话" || cmd == "搜索" {
		return m.handleListSessions(strings.Join(fields[1:], " "))
	}
	switch lower {
	case "运行中", "正在运行":
		return m.handleListSessions("运行中")
	case "下一页", "/next":
		if m.listMode {
			return m.listPage(1)
		}
	case "上一页":
		return m.listPage(-1)
	case "进度", "当前进度", "查进度", "查看进度", "当前进度怎么样", "查看当前进度", "任务进度", "进度如何", "看看进度":
		return m.progress(false)
	case "全部进度", "所有进度", "整体进度", "查看全部进度":
		return m.progress(true)
	case "审批", "待审批":
		return m.approvalStatus()
	case "订阅", "开启通知", "取消订阅", "关闭通知":
		return m.subscribeProject(lower == "订阅" || lower == "开启通知")
	case "最近回复", "最近一次回复", "最后回复":
		return m.history(1, true)
	}
	if cmd == "历史" {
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
		return m.handleStatus()
	}
	if cmd == "/stop" || cmd == "stop" || cmd == "停止" {
		if len(fields) > 1 {
			idx, _ := strconv.Atoi(fields[1])
			r, ok := m.resolveShortIndex(idx)
			if !ok {
				return "请先发「列表」核对编号。"
			}
			return m.stop(r)
		}
		r, ok := m.active()
		if !ok {
			return "未选择会话，请先发「列表」。"
		}
		return m.stop(r)
	}
	// Parse compact and spaced switches before falling through to the agent.
	// A failed switch must not leave the previous recipient armed.
	for _, prefix := range []string{"切换", "切", "查看", "/use", "use"} {
		if !strings.HasPrefix(lower, prefix) {
			continue
		}
		arg := strings.TrimSpace(strings.TrimPrefix(lower, prefix))
		arg = strings.Map(func(r rune) rune {
			if r >= '０' && r <= '９' {
				return '0' + r - '０'
			}
			if r == '＃' {
				return '#'
			}
			return r
		}, arg)
		numberLike := strings.IndexAny(arg, "#0123456789") == 0
		if arg != "" && strings.Trim(arg, "零〇一二三四五六七八九十百两") == "" {
			numberLike = true
		}
		if cmd == prefix || prefix == "切换" || numberLike {
			return m.handleUseSession(arg)
		}
		break
	}
	if cmd == "/new" || cmd == "new" || cmd == "新建" {
		return m.handleNewSession(fields[1:])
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
	if out, handled := m.tryHandleApproval(lower, fields); handled {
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
	if strings.HasPrefix(cmd, "#") {
		return "指定会话的格式为「#编号 内容」，本次未转发。"
	}
	if cmd == "发送" && len(fields) > 1 {
		text = strings.TrimSpace(strings.TrimPrefix(text, "发送"))
	}
	return m.handleActivePrompt(ctx, st, from, ctxTok, text)
}
