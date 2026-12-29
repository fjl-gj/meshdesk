package telegrambot

import (
	"fmt"
	"slices"
	"strings"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/messaging"
)

// Only a short opaque capability goes on the wire. All routing state stays local.
type action struct {
	kind    string
	thread  int64
	target  Target
	arg     string
	page    int
	expires time.Time
}

func (m *Manager) button(thread int64, label string, a action) button {
	now := time.Now()
	if len(m.actions) >= 256 {
		var oldest string
		var expiry time.Time
		for k, v := range m.actions {
			if v.expires.Before(now) {
				delete(m.actions, k)
				continue
			}
			if oldest == "" || v.expires.Before(expiry) {
				oldest, expiry = k, v.expires
			}
		}
		if len(m.actions) >= 256 {
			delete(m.actions, oldest)
		}
	}
	k := nonce()
	a.thread, a.expires = thread, now.Add(15*time.Minute)
	m.actions[k] = a
	return button{Text: short(label, 52), Data: k}
}
func (m *Manager) nav(thread int64) []button {
	return []button{m.button(thread, m.tr("控制中心", "Home"), action{kind: "home"}), m.button(thread, m.tr("项目", "Projects"), action{kind: "projects"})}
}

// Called with mu held. The per-connection wire lock keeps an older progress
// edit from overtaking a completion while allowing Studio to revoke immediately.
func (m *Manager) callLocked(c *connection, method string, p params, out any, guards ...func() bool) error {
	if !m.live(c) {
		return errUnavailable
	}
	revision := m.revision
	m.mu.Unlock()
	c.wire.Lock()
	m.mu.Lock()
	if !m.live(c) || m.revision != revision || (len(guards) > 0 && !guards[0]()) {
		c.wire.Unlock()
		return errUnavailable
	}
	m.mu.Unlock()
	err := c.api.call(c.ctx, method, p, out)
	c.wire.Unlock()
	m.mu.Lock()
	if !m.live(c) || m.revision != revision {
		return errUnavailable
	}
	if err != nil {
		m.problem = err.Error()
	}
	return err
}

func (m *Manager) sendTo(c *connection, chat, thread, edit int64, text string, k keyboard, guards ...func() bool) (int64, error) {
	if !m.live(c) {
		return 0, errUnavailable
	}
	p := params{"chat_id": chat, "text": clean(text), "link_preview_options": params{"is_disabled": true}, "protect_content": true}
	method := "sendMessage"
	if edit > 0 {
		method = "editMessageText"
		p["message_id"] = edit
		delete(p, "protect_content")
	} else if thread > 0 {
		p["message_thread_id"] = thread
	}
	if len(k) > 0 {
		p["reply_markup"] = params{"inline_keyboard": k}
	}
	var msg message
	err := m.callLocked(c, method, p, &msg, guards...)
	if err != nil {
		return 0, err
	}
	if edit > 0 {
		return edit, nil
	}
	if msg.ID <= 0 || msg.Chat.ID != chat || msg.Thread != thread {
		return 0, errUnavailable
	}
	return msg.ID, nil
}
func (m *Manager) send(c *connection, thread, edit int64, text string, k keyboard) (int64, error) {
	return m.sendTo(c, m.state.Owner, thread, edit, text, k)
}
func (m *Manager) invalid(c *connection, thread int64) {
	m.send(c, thread, 0, m.tr("目标或按钮已失效，未转发。请重新选择会话。", "Target or button expired. Nothing sent. Select a session again."), keyboard{m.nav(thread)})
}
func (m *Manager) permitted(dir string, write bool) bool {
	g := m.Capture(dir)
	if g == nil {
		return false
	}
	a := m.backend.Access(dir)
	if write {
		return (g.level == "chat" || g.level == "control") && (a == "chat" || a == "control")
	}
	return a == "view" || a == "chat" || a == "control"
}
func (m *Manager) resolve(t Target) (messaging.Session, bool) {
	if t.ID == "" || !m.permitted(t.Dir, false) {
		return messaging.Session{}, false
	}
	s, ok := m.backend.ResolveSession(t.ID)
	return s, ok && matchesSession(t, s)
}

func matchesSession(t Target, s messaging.Session) bool {
	// ResolveSession may return a canonical Bridge ID for a former native
	// alias. Never accept a different workspace or provider as an alias.
	return s.ID != "" && s.ProviderID == t.Provider && s.Workdir == t.Dir &&
		(t.OriginForm == "" || t.OriginForm == s.OriginForm) && s.Access != "locked" && s.Access != "hidden"
}

// A legacy topic can acquire a canonical ID only via the backend's unique
// lookup. Persist the new scope before sending any prompt to that topic.
func (m *Manager) pinThread(th int64, t Target) bool {
	old := m.state.Threads[th]
	if th == 0 || old == t {
		return true
	}
	s, ok := m.resolve(old)
	if !ok || target(s) != t {
		return false
	}
	m.state.Threads[th] = t
	if m.save() != nil {
		m.state.Threads[th] = old
		return false
	}
	return true
}
func (m *Manager) threadOf(t Target) int64 {
	if m.state.Settings.Level == "notify" {
		return 0
	}
	if m.state.Settings.Topics {
		for id, entry := range m.state.Threads {
			if entry == t {
				return id
			}
		}
		for id, entry := range m.state.Threads {
			if entry.Dir == t.Dir && entry.Provider == t.Provider {
				if s, ok := m.resolve(entry); ok && target(s) == t {
					return id
				}
			}
		}
	}
	return 0
}
func (m *Manager) selected(thread int64) Target {
	if m.state.Settings.Level == "notify" {
		return Target{}
	}
	if m.state.Settings.Topics {
		if thread > 0 {
			return m.state.Threads[thread]
		}
		return Target{}
	}
	if thread != 0 {
		return Target{}
	}
	return m.current
}
func (m *Manager) header(s messaging.Session) string {
	return fmt.Sprintf("💻 %s · P%d · %s · %s\n%s · %s", short(m.backend.DeviceName(), 32), slices.Index(m.state.Settings.Dirs, s.Workdir)+1, short(m.project(s.Workdir), 36), m.providerLabel(short(s.ProviderID, 28), s.OriginForm), m.tag(target(s)), short(s.Title, 55))
}
func (m *Manager) chatHint() string {
	if m.state.Settings.Level == "notify" {
		return m.tr("仅接收通知，选择项目管理订阅。", "Notifications only. Select a project to subscribe.")
	}
	if m.state.Settings.Level == "view" {
		return m.tr("仅可查看。选择会话后可查看最近记录。", "View only. Select a session to read its history.")
	}
	if m.state.Settings.Topics {
		return m.tr("独立话题已开启。选择会话后，在对应话题中发送消息。", "Topics are on. Select a session and send messages in its topic.")
	}
	return m.tr("普通私聊。选择会话后，请核对项目和会话再发送消息。", "Private chat. Select a session and check its project before sending messages.")
}
func (m *Manager) home(c *connection, thread int64) {
	btn := func(label, kind string) button { return m.button(thread, label, action{kind: kind}) }
	k := keyboard{
		{btn(m.tr("📂 我的项目", "📂 Projects"), "projects"), btn(m.tr("💬 最近会话", "💬 Recent"), "list")},
		{btn(m.tr("▶ 运行任务", "▶ Running"), "running"), btn(m.tr("待处理", "Pending"), "pending")},
	}
	text := "MeshDesk · " + short(m.backend.DeviceName(), 40) + "\n" + m.tr("用 /search 关键词 搜索，/help 查看命令。", "Use /search query or /help.")
	text += "\n" + m.chatHint()
	if m.state.Settings.Level == "notify" {
		k = k[:1]
		k[0] = k[0][:1]
	}
	if s, ok := m.resolve(m.selected(thread)); ok {
		text += "\n\n" + m.header(s)
	}
	m.send(c, thread, 0, text, k)
}

// Build a route without sending anything. Receipts and input pauses reach
// disk with the consumed update cursor before any external side effect.
func (m *Manager) planRoute(c *connection, msg *message, text string, fresh bool) (func(), *receipt) {
	thread := msg.Thread
	fields := strings.Fields(text)
	cmd := strings.ToLower(fields[0])
	if strings.HasPrefix(cmd, "/") {
		name, to, ok := strings.Cut(cmd, "@")
		if ok && !strings.EqualFold(to, m.state.Bot.Username) {
			return nil, nil
		}
		cmd = name
	}
	t := m.selected(thread)
	if !fresh {
		// A switch and the following prompt may straddle the freshness
		// cutoff. Disarm only this selection, without replaying the command.
		if t.ID != "" && (cmd == "/new" || cmd == "新建" || isSwitch(cmd)) {
			m.pauseTarget(thread)
		}
		return nil, nil
	}
	if thread != 0 && t.ID == "" {
		return func() { m.invalid(c, thread) }, nil
	}
	switch cmd {
	case "/start", "/menu", "菜单":
		return func() { m.home(c, thread) }, nil
	case "/help", "帮助":
		return func() {
			m.send(c, thread, 0, m.tr("/projects 项目 · /list 最近会话\n/search 关键词 · /running 运行任务\n/history 历史 · /pending 待审批\n/new 新建 · /subscribe 订阅 · /unsubscribe 取消订阅\n/status 进度 · /stop 停止当前 · /clearqueue 撤回本人排队消息\n/send 原文发送 · 审批请使用 Studio 或 Go。", "/projects · /list · /search query · /running · /history · /pending · /new · /subscribe · /unsubscribe\n/status · /stop current · /clearqueue remove my queued messages\n/send literal text · Approve only in Studio or Go.")+"\n"+m.chatHint(), keyboard{m.nav(thread)})
		}, nil
	case "/projects", "项目":
		return func() { m.list(c, thread, action{kind: "projects"}) }, nil
	case "/list", "列表":
		return func() { m.list(c, thread, action{kind: "list"}) }, nil
	case "/search", "搜索":
		return func() { m.list(c, thread, action{kind: "list", arg: strings.Join(fields[1:], " ")}) }, nil
	case "/running", "运行中":
		return func() { m.list(c, thread, action{kind: "running"}) }, nil
	case "/pending", "待审批", "审批":
		return func() { m.list(c, thread, action{kind: "pending"}) }, nil
	case "y", "yes", "n", "no", "同意", "拒绝", "放行", "批准", "取消":
		return func() {
			m.send(c, thread, 0, m.tr("请在 Studio 或 Go 审批。作为普通消息请使用「发送 内容」。", "Approve in Studio or Go. Use /send for literal text."), nil)
		}, nil
	case "/history", "历史", "最近回复", "最后回复":
		return func() { m.history(c, thread, t) }, nil
	case "/new", "新建":
		if t.ID == "" {
			return func() { m.list(c, thread, action{kind: "projects"}) }, nil
		}
		m.pauseTarget(thread)
		return func() { m.providers(c, thread, t) }, nil
	case "/subscribe", "订阅", "/unsubscribe", "取消订阅":
		if t.ID == "" {
			return func() { m.list(c, thread, action{kind: "projects"}) }, nil
		}
		return func() { m.subscribe(c, thread, t.Dir, cmd == "/subscribe" || cmd == "订阅") }, nil
	}
	arg := strings.TrimSpace(strings.TrimPrefix(text, fields[0]))
	kind, index := messaging.Control(strings.TrimSpace(cmd + " " + arg))
	if kind == "running" || (kind == "progress" && t.ID == "") {
		return func() { m.list(c, thread, action{kind: "running"}) }, nil
	}
	if kind == "progress" {
		return func() { m.status(c, thread, t) }, nil
	}
	if kind != "" {
		return func() {
			if m.state.Paused[thread] || kind == "invalid" || index != "" || (msg.Reply != nil && msg.Reply.ID != thread) {
				m.send(c, thread, 0, m.tr("未执行。请进入目标会话，直接发送「停止」或「清空队列」。", "Nothing changed. Select a session and send /stop or /clearqueue directly."), nil)
				return
			}
			m.stopTask(c, thread, t, kind == "queue")
		}, nil
	}
	if isSwitch(cmd) {
		m.pauseTarget(thread)
		return func() { m.list(c, thread, action{kind: "list"}) }, nil
	}
	if m.state.Paused[thread] {
		return func() { m.invalid(c, thread) }, nil
	}
	if cmd == "发送" || cmd == "/send" {
		text = arg
	} else if strings.HasPrefix(cmd, "/") {
		return func() { m.home(c, thread) }, nil
	}
	if t.ID == "" || text == "" {
		return func() { m.home(c, thread) }, nil
	}
	// A reply to an older task must never fall through to the current selection.
	if msg.Reply != nil && msg.Reply.ID != thread && m.replies[msg.Reply.ID] != t {
		return func() { m.invalid(c, thread) }, nil
	}
	r := &receipt{ID: nonce(), Thread: thread, Message: msg.ID}
	return func() { m.submit(c, thread, t, text, r) }, r
}

func (m *Manager) pauseTarget(th int64) {
	if th == 0 {
		m.current = Target{}
	} else if m.state.Threads[th].ID != "" {
		// Do not delete the topic mapping or move the original job's
		// notifications. Only direct input is paused until re-selection.
		if m.state.Paused == nil {
			m.state.Paused = make(map[int64]bool)
		}
		m.state.Paused[th] = true
	}
}

func isSwitch(cmd string) bool {
	if strings.HasPrefix(cmd, "切换") || cmd == "/use" || cmd == "use" || strings.HasPrefix(cmd, "#") || strings.HasPrefix(cmd, "＃") {
		return true
	}
	for _, prefix := range []string{"切", "查看"} {
		if rest, ok := strings.CutPrefix(cmd, prefix); ok {
			return rest == "" || strings.IndexAny(messaging.IndexArg(rest), "0123456789零〇一二三四五六七八九十百两") == 0
		}
	}
	return false
}

func (m *Manager) status(c *connection, th int64, t Target) {
	s, ok := m.resolve(t)
	if !ok {
		m.invalid(c, th)
		return
	}
	label := m.tr("空闲", "Idle")
	if s.Running {
		label = m.tr("运行中", "Running")
	}
	if s.Pending {
		label = m.tr("待审批", "Pending approval")
	}
	m.send(c, th, 0, fmt.Sprintf("%s\n%s · %s %d", m.header(s), label, m.tr("排队", "Queued"), s.Queue), nil)
}

func (m *Manager) stopTask(c *connection, th int64, t Target, queue bool) {
	b, supported := m.backend.(interface{ StopTelegram(*Job, string, bool) bool })
	s, ok := m.resolve(t)
	if !ok || !m.permitted(t.Dir, true) || !supported {
		m.invalid(c, th)
		return
	}
	job := m.Observe(target(s))
	if job == nil {
		m.invalid(c, th)
		return
	}
	job.Thread = th
	label := m.tr("任务已变化或没有可操作的任务。请发「进度」核对。", "No matching task or task changed. Check /status.")
	if (queue || (s.Running && s.RunID != "")) && b.StopTelegram(job, s.RunID, queue) {
		if queue {
			label = m.tr("已撤回本人排队的消息。", "Your queued messages were removed.")
		} else {
			label = m.tr("已请求停止当前任务。排队消息会继续执行。", "Stop requested. Queued tasks will continue.")
		}
	}
	m.send(c, th, 0, m.header(s)+"\n"+label, nil)
}
func (m *Manager) ownerCallback(q *callback) bool {
	msg := q.Message
	return m.state.Owner > 0 && !q.From.Bot && q.From.ID == m.state.Owner &&
		msg.Chat.Type == "private" && msg.Chat.ID == m.state.Owner && msg.From.ID == m.state.Bot.ID
}

func (m *Manager) openButtonThread(q *callback) int64 {
	a := m.actions[q.Data]
	if a.kind != "open" || a.thread != q.Message.Thread || !m.ownerCallback(q) {
		return 0
	}
	if th := m.threadOf(a.target); th != 0 {
		return th
	}
	// The thread may already have been pinned to a canonical session
	// since this button was rendered for its native alias.
	if s, ok := m.resolve(a.target); ok {
		return m.threadOf(target(s))
	}
	return 0
}

func (m *Manager) planClick(c *connection, q *callback) func() {
	msg := q.Message
	if !m.ownerCallback(q) {
		return nil
	}
	a, ok := m.actions[q.Data]
	if !ok || time.Now().After(a.expires) || a.thread != msg.Thread {
		m.pauseTarget(msg.Thread)
		return func() {
			_ = m.callLocked(c, "answerCallbackQuery", params{"callback_query_id": q.ID, "text": m.tr("按钮已失效，请用 /menu 刷新", "Expired. Use /menu to refresh.")}, nil)
		}
	}
	if a.kind == "create" || a.kind == "providers" || a.kind == "open" {
		m.current = Target{}
		m.pauseTarget(msg.Thread)
	}
	return func() { m.click(c, q, a) }
}

func (m *Manager) click(c *connection, q *callback, a action) {
	delete(m.actions, q.Data)
	revision := m.revision
	_ = m.callLocked(c, "answerCallbackQuery", params{"callback_query_id": q.ID}, nil)
	if !m.live(c) || revision != m.revision {
		return
	}
	th := a.thread
	switch a.kind {
	case "home":
		m.home(c, th)
	case "projects", "list", "running", "pending":
		m.list(c, th, a)
	case "open":
		m.open(c, th, a.target)
	case "history":
		m.history(c, th, a.target)
	case "providers":
		m.providers(c, th, a.target)
	case "create":
		if !m.permitted(a.target.Dir, true) || !slices.Contains(m.backend.ListProviders(), a.arg) {
			m.pauseTarget(th)
			m.invalid(c, th)
			return
		}
		s, err := messaging.NewSession(m.backend, a.arg, a.target.Dir, m.tr("Telegram 新会话", "Telegram session"), a.target.OriginForm)
		if err != nil || s.Workdir != a.target.Dir || s.ProviderID != a.arg || (a.target.OriginForm != "" && s.OriginForm != a.target.OriginForm) {
			m.pauseTarget(th)
			m.send(c, th, 0, m.tr("新建失败，请检查来源、项目权限和智能体可用性。", "Cannot create a session. Check the source, project access and agent availability."), keyboard{m.nav(th)})
			return
		}
		m.open(c, th, target(s))
	case "subscribe", "unsubscribe":
		m.subscribe(c, th, a.target.Dir, a.kind == "subscribe")
	case "page":
		m.page(c, th, a.target, a.arg, a.page)
	}
}

func (m *Manager) list(c *connection, th int64, a action) {
	var choices []action
	var labels []string
	heading := m.tr("选择会话", "Select a session")
	notify := m.state.Settings.Level == "notify"
	if a.kind == "projects" {
		heading = m.tr("选择项目", "Select a project")
		for i, dir := range m.state.Settings.Dirs {
			if !m.permitted(dir, false) {
				continue
			}
			choices = append(choices, action{kind: "list", target: Target{Dir: dir}})
			labels = append(labels, fmt.Sprintf("%d · %s", i+1, m.project(dir)))
		}
	} else {
		if a.target.Dir != "" {
			if !m.permitted(a.target.Dir, false) {
				m.invalid(c, th)
				return
			}
			heading = short(m.project(a.target.Dir), 50)
		}
		if !notify {
			needle := strings.ToLower(a.arg)
			for _, s := range m.backend.ListSessions() {
				if (a.target.Dir != "" && s.Workdir != a.target.Dir) || s.Access == "locked" || s.Access == "hidden" || m.Capture(s.Workdir) == nil {
					continue
				}
				if a.kind == "running" && !s.Running && s.Queue == 0 || a.kind == "pending" && !s.Pending {
					continue
				}
				if !strings.Contains(strings.ToLower(s.ProjectName+" "+s.Title+" "+m.providerLabel(s.ProviderID, s.OriginForm)+" "+s.OriginForm), needle) {
					continue
				}
				icon := "💬"
				if s.Running {
					icon = "▶"
				}
				if s.Pending {
					icon = "⏳"
				}
				choices = append(choices, action{kind: "open", target: target(s)})
				labels = append(labels, m.sessionLabel(icon, s))
			}
		}
	}
	const size = 6
	start := min(a.page*size, len(choices))
	end := min(len(choices), start+size)
	var k keyboard
	for i := start; i < end; i++ {
		k = append(k, []button{m.button(th, labels[i], choices[i])})
	}
	var pages []button
	if start > 0 {
		prev := a
		prev.page--
		pages = append(pages, m.button(th, m.tr("上一页", "Previous"), prev))
	}
	if end < len(choices) {
		next := a
		next.page++
		pages = append(pages, m.button(th, m.tr("下一页", "Next"), next))
	}
	if len(pages) > 0 {
		k = append(k, pages)
	}
	if d := a.target.Dir; d != "" {
		if m.permitted(d, true) {
			k = append(k, []button{m.button(th, m.tr("＋ 新建会话", "＋ New session"), action{kind: "providers", target: a.target})})
		}
		label, kind := m.tr("订阅项目", "Subscribe"), "subscribe"
		if _, ok := m.state.Subscriptions[d]; ok {
			label, kind = m.tr("取消订阅", "Unsubscribe"), "unsubscribe"
		}
		k = append(k, []button{m.button(th, label, action{kind: kind, target: a.target})})
	}
	k = append(k, m.nav(th))
	m.send(c, th, 0, fmt.Sprintf("💻 %s · %s (%d)", short(m.backend.DeviceName(), 36), heading, len(choices)), k)
}
func (m *Manager) providers(c *connection, th int64, selection Target) {
	dir := selection.Dir
	if selection.ID != "" {
		s, ok := m.resolve(selection)
		if !ok {
			m.pauseTarget(th)
			m.invalid(c, th)
			return
		}
		selection = target(s)
	}
	if !m.permitted(dir, true) {
		m.pauseTarget(th)
		m.invalid(c, th)
		return
	}
	var k keyboard
	var origins map[string][]string
	if b, ok := m.backend.(interface{ ProviderOrigins() map[string][]string }); ok {
		origins = b.ProviderOrigins()
	}
	for _, id := range m.backend.ListProviders() {
		forms := origins[id]
		if len(forms) == 0 {
			form := ""
			if selection.Provider == id {
				form = selection.OriginForm
			}
			forms = []string{form}
		}
		var row []button
		for _, form := range forms {
			label := m.providerLabel(id, form)
			if selection.Provider == id && form == selection.OriginForm {
				label = "✓ " + label
			}
			row = append(row, m.button(th, label, action{kind: "create", arg: id, target: Target{Dir: dir, Provider: id, OriginForm: form}}))
		}
		k = append(k, row)
	}
	m.send(c, th, 0, short(m.project(dir), 40)+" · "+m.tr("选择智能体，新建会话", "Select an agent to create a session"), append(k, m.nav(th)))
}
func (m *Manager) subscribe(c *connection, th int64, dir string, enable bool) {
	if !m.permitted(dir, false) {
		m.invalid(c, th)
		return
	}
	old := m.state.Subscriptions
	m.state.Subscriptions = make(map[string]time.Time)
	for d, v := range old {
		if d != dir {
			m.state.Subscriptions[d] = v
		}
	}
	label := m.tr("已取消订阅", "Unsubscribed")
	if enable {
		m.state.Subscriptions[dir] = time.Now()
		label = m.tr("已订阅", "Subscribed")
	}
	if m.save() != nil {
		m.state.Subscriptions = old
		label = m.tr("保存失败", "Save failed")
	}
	m.send(c, th, 0, label+" · "+short(m.project(dir), 42), keyboard{m.nav(th)})
}
func (m *Manager) remember(id int64, t Target) {
	if id == 0 {
		return
	}
	if len(m.replies) >= 512 {
		clear(m.replies)
	}
	m.replies[id] = t
}
func (m *Manager) open(c *connection, th int64, t Target) {
	m.current = Target{}
	s, ok := m.resolve(t)
	if !ok || m.state.Settings.Level == "notify" {
		m.pauseTarget(th)
		m.invalid(c, th)
		return
	}
	t = target(s)
	dest := m.threadOf(t)
	if dest != 0 && !m.pinThread(dest, t) {
		m.pauseTarget(th)
		m.invalid(c, th)
		return
	}
	if m.state.Settings.Topics && dest == 0 {
		var topic struct {
			ID int64 `json:"message_thread_id"`
		}
		title := fmt.Sprintf("%s · %s · %s · %s", m.tag(target(s)), short(m.project(t.Dir), 22), m.providerLabel(short(s.ProviderID, 14), s.OriginForm), short(s.Title, 28))
		revision := m.revision
		err := m.callLocked(c, "createForumTopic", params{"chat_id": m.state.Owner, "name": title}, &topic)
		if !m.live(c) || revision != m.revision {
			return
		}
		if err != nil || topic.ID <= 0 || m.state.Threads[topic.ID].ID != "" {
			m.pauseTarget(th)
			m.send(c, th, 0, m.tr("未能创建独立话题。请检查 BotFather 的 Topics 设置，或在 Studio 关闭话题模式。", "Topic creation failed. Check BotFather or disable topics in Studio."), nil)
			return
		}
		dest = topic.ID
		m.state.Threads[dest] = t
		m.pauseTarget(dest)
		if m.save() != nil {
			delete(m.state.Threads, dest)
			delete(m.state.Paused, dest)
			m.pauseTarget(th)
			m.invalid(c, th)
			return
		}
	}
	if _, ok = m.resolve(t); !ok {
		m.pauseTarget(th)
		m.invalid(c, th)
		return
	}
	hint := m.tr("只读", "View only")
	if s.CanChat && m.permitted(t.Dir, true) {
		hint = m.tr("在此发送文字继续对话", "Send a message here to continue")
	}
	k := keyboard{{m.button(dest, m.tr("最近记录", "History"), action{kind: "history", target: t})}, m.nav(dest)}
	id, err := m.send(c, dest, 0, m.header(s)+"\n"+hint, k)
	if err != nil {
		if !m.live(c) {
			return
		}
		m.pauseTarget(th)
		if dest != 0 && th != dest {
			m.send(c, th, 0, m.tr("无法送达原话题。请在 Studio 重置话题映射后重新选择。", "Original topic unavailable. Reset topic links in Studio and select again."), nil)
		}
		return
	}
	if m.state.Paused[dest] {
		delete(m.state.Paused, dest)
		if m.save() != nil {
			m.state.Paused[dest] = true
			m.problem = "storage"
			m.invalid(c, dest)
			return
		}
	}
	m.remember(id, t)
	if dest == 0 {
		m.current = t
	} else if dest != th {
		m.send(c, th, 0, m.header(s), keyboard{{{Text: m.tr("打开话题", "Open topic"), URL: topicURL(m.state.Bot.Username, dest)}}})
	}
}
func (m *Manager) history(c *connection, th int64, t Target) {
	s, ok := m.resolve(t)
	if !ok || m.state.Settings.Level == "notify" || m.selected(th) != t {
		m.invalid(c, th)
		return
	}
	text, err := m.backend.History(s, 3, false)
	if err != nil {
		m.invalid(c, th)
		return
	}
	if text == "" {
		text = m.tr("暂无记录", "No messages")
	}
	m.page(c, th, t, clean(text), 0)
}
func (m *Manager) page(c *connection, th int64, t Target, body string, pos int) {
	s, ok := m.resolve(t)
	if !ok || m.state.Settings.Level == "notify" || m.selected(th) != t {
		m.invalid(c, th)
		return
	}
	r := []rune(body)
	if pos >= len(r) {
		m.invalid(c, th)
		return
	}
	end := min(len(r), pos+1600)
	var k keyboard
	if end < len(r) {
		k = append(k, []button{m.button(th, m.tr("下一页", "Next"), action{kind: "page", target: t, arg: body, page: end})})
	}
	id, _ := m.send(c, th, 0, m.header(s)+"\n"+string(r[pos:end]), append(k, m.nav(th)))
	m.remember(id, t)
}
