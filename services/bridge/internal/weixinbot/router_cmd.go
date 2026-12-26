package weixinbot

import (
	"crypto/sha256"
	"fmt"
	"sort"
	"strconv"
	"strings"
)

func (m *Manager) deviceTag() string {
	if m.backend != nil && strings.TrimSpace(m.backend.DeviceName()) != "" {
		return m.backend.DeviceName()
	}
	return "MeshDesk Studio"
}
func (m *Manager) formatHelp() string {
	return fmt.Sprintf("🖥 %s · 微信直连\n列表 / 运行中 / 搜索 项目名\n下一页 / 上一页 · 切 3 / 查看 3\n#3 任务内容（单次指定）\n进度 / 全部进度 / 最近回复 / 历史 5\n全文 / 代码 1 / 继续（翻阅回复）\n订阅 / 取消订阅（当前项目）\n停止 [编号] · 清空队列（仅本人）\n审批 / y 编号 / n 编号\n新建（沿用当前项目、智能体和来源）\n新建 codex cli 或新建 codex desktop 项目完整路径\n发「发送 内容」可将指令词作为普通消息。", m.deviceTag())
}
func archiveKey(r SessionRef) string { return r.ProviderID + "\x00" + r.Workdir + "\x00" + r.ID }

func sessionProject(r SessionRef) string {
	if r.ProjectName != "" {
		if r.Workdir != "" {
			// Same short reference in lists, receipts and completion notices,
			// even when page order changes or a filter hides the other project.
			sum := sha256.Sum256([]byte(archiveKey(r)))
			return fmt.Sprintf("%s · %x", truncateRunes(r.ProjectName, 22), sum[:4])
		}
		return r.ProjectName
	}
	return "未分组"
}
func sessionLabel(r SessionRef) string {
	label := r.ProviderID
	if r.ProviderLbl != "" {
		label = strings.TrimPrefix(r.ProviderLbl, "ChatGPT / ")
	}
	switch r.OriginForm {
	case "cli":
		return label + " · CLI"
	case "desktop":
		return label + " · 桌面端"
	}
	return label
}
func sessionBucket(r SessionRef) int {
	switch {
	case r.Access == "locked":
		return 3
	case !r.CanChat:
		return 2
	case r.Running:
		return 0
	default:
		return 1
	}
}
func stateLabel(r SessionRef) string {
	if r.Access == "locked" {
		return "需授权"
	}
	if r.Pending {
		return "等待审批"
	}
	if r.Running {
		return "运行中"
	}
	switch r.Outcome {
	case "failed":
		return "执行失败"
	case "succeeded":
		return "已完成"
	case "cancelled":
		return "已停止"
	case "rejected":
		return "已拒绝"
	}
	return "空闲"
}
func (m *Manager) handleListSessions(filter string) string {
	if m.backend == nil {
		return "服务未就绪"
	}
	var rows []SessionRef
	filter = strings.ToLower(strings.TrimSpace(filter))
	for _, s := range m.backend.ListSessions() {
		if s.Access == "hidden" {
			continue
		}
		if filter == "运行中" {
			if !s.Running {
				continue
			}
		} else if filter != "" && !strings.Contains(strings.ToLower(s.ProviderID+" "+sessionLabel(s)+" "+s.OriginForm+" "+s.ProjectName+" "+s.Title), filter) {
			continue
		}
		rows = append(rows, s)
	}
	sort.SliceStable(rows, func(i, j int) bool { return sessionBucket(rows[i]) < sessionBucket(rows[j]) })
	m.allRefs = rows
	m.page = 0
	m.listMode = true
	m.shortMap = rows
	return m.renderList()
}

const pageSize = 6

func (m *Manager) renderList() string {
	m.version++
	if m.numbers == nil {
		m.numbers = make(map[string]int)
	}
	if len(m.allRefs) == 0 {
		return "没有匹配的会话。发送「列表」查看全部。"
	}
	var sb strings.Builder
	fmt.Fprintf(&sb, "🖥 %s · 会话 %d/%d\n", m.deviceTag(), m.page+1, (len(m.allRefs)+pageSize-1)/pageSize)
	active := m.store.Get().ActiveSessionID
	// Identically named projects should still be distinguishable on a phone.
	names := map[string]string{}
	for _, r := range m.allRefs {
		if r.Workdir == "" {
			continue
		}
		name := r.ProjectName
		if prev, ok := names[name]; ok && prev != r.Workdir {
			names[name] = ""
		} else {
			names[name] = r.Workdir
		}
	}
	prev := -1
	for i := m.page * pageSize; i < min(len(m.allRefs), (m.page+1)*pageSize); i++ {
		s := m.allRefs[i]
		if sessionBucket(s) != prev {
			prev = sessionBucket(s)
			sb.WriteString("\n" + []string{"🟢 运行中", "💬 可继续", "📖 仅查看", "🔒 需授权"}[prev] + "\n")
		}
		mark := ""
		if active == s.ID {
			mark = "▶ "
		}
		name := sessionProject(s)
		if s.Workdir != "" && names[s.ProjectName] == "" {
			parts := strings.Split(strings.ReplaceAll(strings.TrimRight(s.Workdir, "/\\"), "\\", "/"), "/")
			if len(parts) > 1 {
				name = truncateRunes(parts[len(parts)-2], 10) + "/" + name
			}
		}
		// Numbers are stable within a binding. A subsequent search must not
		// transfer a visible number to another project, even on success.
		key := archiveKey(s)
		if m.numbers[key] == 0 {
			m.numbers[key] = len(m.numbers) + 1
		}
		fmt.Fprintf(&sb, "%s[%d] %s · %s", mark, m.numbers[key], name, sessionLabel(s))
		if s.Pending {
			sb.WriteString(" · 待审批")
		}
		if s.Running && !s.CanChat {
			sb.WriteString(" · 运行中")
		}
		if s.Access != "locked" {
			fmt.Fprintf(&sb, "\n    %s", truncateRunes(strings.Join(strings.Fields(s.Title), " "), 36))
		}
		sb.WriteString("\n")
	}
	sb.WriteString("\n切 编号 · 搜索 项目名")
	if m.page > 0 {
		sb.WriteString(" · 上一页")
	}
	if (m.page+1)*pageSize < len(m.allRefs) {
		sb.WriteString(" · 下一页")
	}
	return sb.String()
}
func (m *Manager) listPage(step int) string {
	target := m.page + step
	if target < 0 || target*pageSize >= len(m.allRefs) {
		return "没有更多会话，发送「列表」刷新。"
	}
	// Keep the original numbering while checking revocations on every page.
	if _, ok := m.backend.(LiveBackend); ok {
		refreshed := make(map[string]SessionRef)
		for _, r := range m.backend.ListSessions() {
			refreshed[r.ID] = r
		}
		for i, old := range m.allRefs {
			r, ok := refreshed[old.ID]
			if !ok || r.Access != old.Access || r.Workdir != old.Workdir || r.ProviderID != old.ProviderID || r.OriginForm != old.OriginForm {
				m.shortMap = nil
				m.allRefs = nil
				return "会话或权限已变化，请重新发送「列表」。"
			}
			// A number authorizes stopping only the last run actually shown
			// for that number. Never refresh an off-screen page's RunID.
			if i/pageSize == target {
				m.allRefs[i] = r
			}
		}
	}
	m.page = target
	return m.renderList()
}
func (m *Manager) fresh(ref SessionRef) (SessionRef, bool) {
	if live, ok := m.backend.(LiveBackend); ok {
		cur, found := live.ResolveSession(ref.ID)
		if !found || cur.Access == "hidden" || cur.ProviderID != ref.ProviderID || (ref.OriginForm != "" && ref.OriginForm != cur.OriginForm) || (ref.Workdir != "" && cur.Workdir != ref.Workdir && cur.Access != "locked") {
			return SessionRef{}, false
		}
		return cur, true
	}
	if m.backend != nil {
		for _, r := range m.backend.ListSessions() {
			if r.ID == ref.ID {
				return r, true
			}
		}
	}
	return SessionRef{}, false
}
func (m *Manager) resolveShortIndex(idx int) (SessionRef, bool) {
	for _, seen := range m.shortMap[:min(len(m.shortMap), (m.page+1)*pageSize)] {
		if idx > 0 && m.numbers[archiveKey(seen)] == idx {
			ref, ok := m.fresh(seen)
			return ref, ok && ref.Workdir == seen.Workdir && ref.Access == seen.Access && ref.ProviderID == seen.ProviderID
		}
	}
	return SessionRef{}, false
}
func (m *Manager) resolveStopIndex(idx int) (SessionRef, bool) {
	ref, ok := m.resolveShortIndex(idx)
	if ok {
		for _, seen := range m.shortMap {
			if m.numbers[archiveKey(seen)] == idx {
				return ref, seen.RunID == ref.RunID
			}
		}
	}
	return SessionRef{}, false
}
func (m *Manager) resolveSelection(st PersistedState) (SessionRef, bool) {
	if st.ActiveSessionID == "" {
		return SessionRef{}, false
	}
	ref, ok := m.fresh(SessionRef{ID: st.ActiveSessionID, ProviderID: st.ActiveProvider, Workdir: st.ActiveWorkdir, OriginForm: st.ActiveOrigin})
	if !ok || ref.Access == "locked" {
		return ref, ok
	}
	if ref.Workdir != st.ActiveWorkdir || ref.ProviderID != st.ActiveProvider {
		return SessionRef{}, false
	}
	return ref, true
}
func (m *Manager) active() (SessionRef, bool) {
	if m.suspended {
		return SessionRef{}, false
	}
	st := m.store.Get()
	ref, ok := m.resolveSelection(st)
	if !ok || ref.Access == "locked" {
		return ref, ok
	}
	if ref.ID != st.ActiveSessionID || ref.OriginForm != st.ActiveOrigin {
		// The backend has matched the native history to a canonical Bridge ID.
		// Keep reply archives, approvals and the Studio status on that ID too.
		if err := m.store.Update(func(s *PersistedState) { s.ActiveSessionID, s.ActiveOrigin = ref.ID, ref.OriginForm }); err != nil {
			return SessionRef{}, false
		}
	}
	return ref, true
}
func (m *Manager) suspendTarget() {
	clear(m.aprCodes)
	m.suspended = true
	m.listMode = false
	m.mu.Lock()
	m.lastReply = nil
	m.replyID = ""
	m.mu.Unlock()
}
func (m *Manager) clearTarget() error {
	m.suspendTarget()
	return m.store.recordInbound(0, "", true)
}
func (m *Manager) selectTarget(ref SessionRef) string {
	clear(m.aprCodes)
	if ref.Access == "locked" {
		m.clearTarget()
		return "🔒 " + sessionProject(ref) + " 尚未授权，已暂停转发。\n请在电脑端「设置 → 服务与目录 → 授权项目目录」添加该项目，再发「列表」重新选择。"
	}
	if m.selection != nil {
		*m.selection = ref
		return m.targetMessage(ref)
	}
	if err := m.store.Update(func(s *PersistedState) {
		s.ActiveSessionID = ref.ID
		s.ActiveProvider = ref.ProviderID
		s.ActiveOrigin = ref.OriginForm
		s.ActiveTitle = ref.Title
		s.ActiveWorkdir = ref.Workdir
	}); err != nil {
		m.clearTarget()
		return "保存会话失败，已暂停转发，请重新选择。"
	}
	m.suspended = false
	m.listMode = false
	m.mu.Lock()
	m.lastReply = m.replies[archiveKey(ref)]
	m.replyID = ref.ID
	m.mu.Unlock()
	return m.targetMessage(ref)
}
func (m *Manager) targetMessage(ref SessionRef) string {
	label := "可直接发文字继续对话"
	if !ref.CanChat {
		label = "仅查看，可发送「历史 5」或「最近回复」"
	} else if ref.Running {
		label = "任务运行中，新消息将按顺序排队"
	}
	return fmt.Sprintf("📍 已锁定 [%s · %s · %s]\n%s\n%s", m.deviceTag(), sessionLabel(ref), sessionProject(ref), ref.Title, label)
}
func (m *Manager) handleUseSession(arg string) string {
	idx, err := strconv.Atoi(arg)
	if err == nil && strings.Trim(arg, "0123456789") == "" {
		if ref, ok := m.resolveShortIndex(idx); ok {
			return m.selectTarget(ref)
		}
	}
	m.clearTarget()
	return "编号不可用，已暂停转发。请先发「列表」再选编号。"
}
