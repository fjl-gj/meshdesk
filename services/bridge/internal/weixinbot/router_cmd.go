package weixinbot

import (
	"fmt"
	"strconv"
	"strings"
)

func (m *Manager) deviceTag() string {
	if m.backend != nil && strings.TrimSpace(m.backend.DeviceName()) != "" {
		return strings.TrimSpace(m.backend.DeviceName())
	}
	return "MeshDesk Studio"
}

func (m *Manager) formatHelp() string {
	return fmt.Sprintf("🤖 [%s] 微信直连指令说明\n"+
		"• 列表 / /ls [软件名] — 查看最近会话与编号\n"+
		"• 切 1 / /use 1 — 锁定要对话的会话\n"+
		"• #2 内容 — 单条发给 2 号会话（不切换默认）\n"+
		"• 新建 codex [目录] — 新建远程会话\n"+
		"• 状态 / /status — 查看本机智能体与待审批\n"+
		"• 停止 / /stop — 中断当前运行任务\n" +
		"• 全文 / 下一页 / 代码 — 展开长回复或提取代码块\n" +
		"• y [编号] / n [编号] — 放行或拒绝高危审批\n" +
		"锁定会话后，直接发文字即可续聊。", m.deviceTag())
}

func (m *Manager) handleListSessions(filter string) string {
	if m.backend == nil {
		return "服务未就绪"
	}
	all := m.backend.ListSessions()
	var filtered []SessionRef
	for _, s := range all {
		if filter != "" {
			hay := strings.ToLower(s.ProviderID + " " + s.ProviderLbl + " " + s.ProjectName + " " + s.Title)
			if !strings.Contains(hay, filter) {
				continue
			}
		}
		filtered = append(filtered, s)
		if len(filtered) >= 10 {
			break
		}
	}
	m.mu.Lock()
	m.shortMap = filtered
	m.mu.Unlock()
	if len(filtered) == 0 {
		return fmt.Sprintf("🖥️ [%s] 暂无匹配会话。\n可发送「新建 codex」开一条新会话。", m.deviceTag())
	}
	activeID := m.store.Get().ActiveSessionID
	var sb strings.Builder
	fmt.Fprintf(&sb, "🖥️ [%s] 最近会话：\n", m.deviceTag())
	for i, s := range filtered {
		mark := "  "
		if s.ID == activeID {
			mark = "▶ "
		}
		prov := s.ProviderLbl
		if prov == "" {
			prov = s.ProviderID
		}
		proj := s.ProjectName
		if proj == "" {
			proj = "未分组"
		}
		flag := ""
		if s.Running {
			flag = " [运行中]"
		} else if !s.CanChat {
			flag = " [只读历史]"
		}
		fmt.Fprintf(&sb, "%s[%d] %s · %s｜%s%s\n", mark, i+1, prov, proj, truncateRunes(s.Title, 28), flag)
	}
	sb.WriteString("回复「切 编号」锁定会话，例如：切 1")
	return sb.String()
}

func (m *Manager) resolveShortIndex(idx int) (SessionRef, bool) {
	m.mu.Lock()
	list := m.shortMap
	m.mu.Unlock()
	if len(list) == 0 && m.backend != nil {
		all := m.backend.ListSessions()
		if len(all) > 10 {
			all = all[:10]
		}
		m.mu.Lock()
		m.shortMap = all
		list = all
		m.mu.Unlock()
	}
	if idx < 1 || idx > len(list) {
		return SessionRef{}, false
	}
	return list[idx-1], true
}

func (m *Manager) handleUseSession(arg string) string {
	idx, err := strconv.Atoi(strings.TrimPrefix(strings.TrimSpace(arg), "#"))
	if err != nil || idx < 1 {
		return "编号格式有误，请输入数字，例如：切 1"
	}
	ref, ok := m.resolveShortIndex(idx)
	if !ok {
		return "未找到该编号，请先发送「列表」刷新会话序号。"
	}
	_ = m.store.Update(func(s *PersistedState) {
		s.ActiveSessionID = ref.ID
		s.ActiveProvider = ref.ProviderID
		s.ActiveTitle = ref.Title
		s.ActiveWorkdir = ref.Workdir
	})
	proj := ref.ProjectName
	if proj == "" {
		proj = "未分组"
	}
	warn := ""
	if !ref.CanChat {
		warn = "\n⚠️ 注意：该会话为桌面只读历史，可能无法直接续聊，建议用「新建」开启 CLI 会话。"
	}
	return fmt.Sprintf("📍 已锁定 [%s · %s · %s]\n会话：%s%s\n现在直接发文字即可继续对话。",
		m.deviceTag(), ref.ProviderID, proj, ref.Title, warn)
}
