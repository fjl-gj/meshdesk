package weixinbot

import (
	"context"
	"strconv"
	"strings"
	"time"
)

func (m *Manager) handleInboundMessage(ctx context.Context, msg InboundMsg) {
	if msg.MessageType != 1 {
		return
	}
	if msg.MessageID != 0 && m.isDuplicate(msg.MessageID) {
		return
	}
	st := m.store.Get()
	from := strings.TrimSpace(msg.FromUserID)
	if st.OwnerUserID != "" && from != st.OwnerUserID {
		return
	}
	text := extractInboundText(msg)
	if text == "" {
		return
	}
	ctxTok := strings.TrimSpace(msg.ContextToken)
	if ctxTok != "" {
		_ = m.store.Update(func(s *PersistedState) {
			s.LastContextToken = ctxTok
		})
	}
	m.mu.Lock()
	m.lastMsgAt = time.Now()
	m.mu.Unlock()

	reply := m.routeCommand(ctx, st, from, ctxTok, text)
	if strings.TrimSpace(reply) == "" {
		return
	}
	_ = m.client.SendTextSplit(ctx, st.BaseURL, st.BotToken, from, ctxTok, reply)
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
	if cmd == "/ls" || cmd == "ls" || cmd == "列表" || cmd == "会话" {
		filter := ""
		if len(fields) > 1 {
			filter = strings.ToLower(fields[1])
		}
		return m.handleListSessions(filter)
	}
	if cmd == "/status" || cmd == "status" || cmd == "状态" {
		return m.handleStatus()
	}
	if cmd == "/stop" || cmd == "stop" || cmd == "停止" {
		return m.handleStop(st)
	}
	if cmd == "/use" || cmd == "use" || cmd == "切换" || cmd == "切" {
		if len(fields) < 2 {
			return "请指定编号，例如：切 1 或 /use 1（先发「列表」查看编号）"
		}
		return m.handleUseSession(fields[1])
	}
	if cmd == "/new" || cmd == "new" || cmd == "新建" {
		return m.handleNewSession(fields[1:])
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
	return m.handleActivePrompt(ctx, st, from, ctxTok, text)
}
