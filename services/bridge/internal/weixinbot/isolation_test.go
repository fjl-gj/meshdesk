package weixinbot

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

type liveFixture struct {
	*fakeBackend
	starts atomic.Int32
}

func (f *liveFixture) ResolveSession(id string) (SessionRef, bool) {
	for _, r := range f.ListSessions() {
		if r.ID == id {
			return r, true
		}
	}
	return SessionRef{}, false
}
func (f *liveFixture) StartTurn(ctx context.Context, r SessionRef, prompt string) (bool, error) {
	f.starts.Add(1)
	_, queued, err := f.RunTurn(ctx, r.ID, prompt)
	return queued, err
}
func (f *liveFixture) History(r SessionRef, n int, last bool) (string, error) {
	return fmt.Sprintf("history-%s-%d-%t", r.ID, n, last), nil
}
func makeRouter(t *testing.T) (*Manager, *liveFixture) {
	t.Helper()
	bk := &liveFixture{fakeBackend: &fakeBackend{sessions: []SessionRef{
		{ID: "a", ProviderID: "codex", ProjectName: "same", Workdir: "one/same", Access: "control", CanChat: true, Title: "first", Running: true},
		{ID: "b", ProviderID: "codex", ProjectName: "same", Workdir: "two/same", Access: "control", CanChat: true, Title: "second"},
		{ID: "c", ProviderID: "antigravity", ProjectName: "conload", Access: "locked", Title: "private"},
		{ID: "d", ProviderID: "unit", ProjectName: "hidden", Access: "hidden", Title: "secret"},
	}, decided: map[string]bool{}}}
	m := NewManager(filepath.Join(t.TempDir(), "wx.json"), bk)
	return m, bk
}
func issue(m *Manager, text string) string {
	m.routeMu.Lock()
	defer m.routeMu.Unlock()
	var offered approvalDelivery
	reply := m.routeCommand(context.Background(), m.store.Get(), "owner", "ctx", text, &offered)
	offered.markDelivered()
	return reply
}
func TestWeixinDeniedSwitchAndNoRelay(t *testing.T) {
	m, b := makeRouter(t)
	list := issue(m, "列表")
	if strings.Contains(list, "private") || strings.Contains(list, "secret") || !strings.Contains(list, "需授权") {
		t.Fatal(list)
	}
	for _, cmd := range []string{"切 1", "切 3", "列一下当前整体进度和情况 给出完整的信息"} {
		issue(m, cmd)
	}
	if m.store.Get().ActiveSessionID != "" || b.starts.Load() != 0 {
		t.Fatal("forwarded to previous session")
	}
	issue(m, "切 1")
	issue(m, "#2 only")
	if m.store.Get().ActiveSessionID != "a" || b.lastRunID != "b" {
		t.Fatal("single turn changed active project")
	}
	if got := issue(m, "历史 5"); !strings.Contains(got, "history-a-5-false") {
		t.Fatal(got)
	}
	if got := issue(m, "最近回复"); !strings.Contains(got, "history-a-1-true") {
		t.Fatal(got)
	}
	issue(m, "停止 2")
	if b.stoppedID != "b" {
		t.Fatal("wrong stop target")
	}
	issue(m, "全部进度")
	issue(m, "进度")
	issue(m, "审批")
	issue(m, "搜索 不存在")
	issue(m, "切 1")
	issue(m, "must not send")
	if b.starts.Load() != 1 || m.store.Get().ActiveSessionID != "" {
		t.Fatal("empty search reused old number")
	}
}
func TestWeixinListPagingAndScopedDecisions(t *testing.T) {
	m, b := makeRouter(t)
	for i := 0; i < 8; i++ {
		b.sessions = append(b.sessions, SessionRef{ID: fmt.Sprint(i), ProviderID: "codex", Access: "chat", CanChat: true, Title: fmt.Sprint(i)})
	}
	if text := issue(m, "列表"); !strings.Contains(text, "下一页") {
		t.Fatal(text)
	}
	if text := issue(m, "下一页"); !strings.Contains(text, "[7]") {
		t.Fatal(text)
	}
	issue(m, "上一页")
	issue(m, "切 1")
	b.approvals = []ApprovalRef{{ID: "target-a", SessionID: "a"}, {ID: "target-b", SessionID: "b"}}
	status := issue(m, "审批")
	first := shownCodes(status)
	if len(first) != 1 {
		t.Fatal(status)
	}
	issue(m, "切 2")
	issue(m, "y "+first[0])
	issue(m, "y")
	if len(b.decided) != 0 {
		t.Fatal("wrong or missing code accepted")
	}
	second := shownCodes(issue(m, "审批"))
	if len(second) != 1 || second[0] == first[0] {
		t.Fatal("missing or reused code")
	}
	issue(m, "y "+second[0])
	if !b.decided["target-b"] {
		t.Fatal("expected target-b")
	}
	b.sessions[1].Access = "view"
	b.sessions[1].CanChat = false
	issue(m, "send after downgrade")
	if b.starts.Load() != 0 {
		t.Fatal("stale access reused")
	}
}
func TestWeixinReplyAndBindingIsolation(t *testing.T) {
	m, b := makeRouter(t)
	var sends atomic.Int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { sends.Add(1); fmt.Fprint(w, `{"ret":0}`) }))
	defer srv.Close()
	m.SetClient(NewClient(srv.URL))
	ctx, cancel := context.WithCancel(context.Background())
	m.binding, m.pollCancel = ctx, cancel
	_ = m.store.Save(PersistedState{OwnerUserID: "owner", BotToken: "fixture", LastContextToken: "fixture", BaseURL: srv.URL})
	issue(m, "列表")
	issue(m, "切 1")
	issue(m, "订阅")
	m.NotifyResult(ctx, b.sessions[1], false, "succeeded", "not subscribed", time.Second)
	if sends.Load() != 0 {
		t.Fatal("same name subscription crossed project")
	}
	m.NotifyResult(ctx, b.sessions[0], false, "failed", "", time.Second)
	issue(m, "切 2")
	m.NotifyResult(ctx, b.sessions[0], true, "succeeded", "private-a", time.Second)
	if strings.Contains(issue(m, "全文"), "private-a") {
		t.Fatal("late result replaced active reply")
	}
	issue(m, "切 1")
	if !strings.Contains(issue(m, "全文"), "private-a") {
		t.Fatal("own archived reply missing")
	}
	if err := m.Disconnect(); err != nil {
		t.Fatal(err)
	}
	if m.lastReply != nil || len(m.replies) != 0 || len(m.shortMap) != 0 || len(m.aprCodes) != 0 || m.Binding() != nil || ctx.Err() == nil || NewStateStore(m.store.path).Get().OwnerUserID != "" {
		t.Fatal("stale binding state")
	}
	m.NotifyResult(ctx, b.sessions[0], true, "succeeded", "previous owner", time.Second)
	if sends.Load() != 2 {
		t.Fatal("late result sent after disconnect")
	}
}
func TestWeixinOrderedPollConcurrentDuplicateAndOwnerCheck(t *testing.T) {
	m, b := makeRouter(t)
	message := func(id int64, from, text string) InboundMsg {
		return InboundMsg{MessageID: id, MessageType: 1, FromUserID: from, ContextToken: "fixture", ItemList: []MsgItem{{Type: 1, TextItem: &TextItem{Text: text}}}}
	}
	var first atomic.Bool
	done := make(chan struct{})
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if strings.HasSuffix(r.URL.Path, "getupdates") {
			if first.CompareAndSwap(false, true) {
				_ = json.NewEncoder(w).Encode(UpdatesResp{GetUpdatesBuf: "seen", Msgs: []InboundMsg{
					message(1, "owner", "列表"), message(2, "owner", "切 1"), message(3, "owner", "切 2"), message(4, "owner", "second-only"),
				}})
				return
			}
			select {
			case <-done:
			case <-r.Context().Done():
			}
			return
		}
		fmt.Fprint(w, `{"ret":0}`)
	}))
	defer srv.Close()
	defer close(done)
	m.SetClient(NewClient(srv.URL))
	_ = m.store.Save(PersistedState{BotToken: "fixture", BaseURL: srv.URL})
	m.handleInboundMessage(context.Background(), message(10, "owner", "列表"))
	if len(m.shortMap) > 0 {
		t.Fatal("missing owner failed open")
	}
	_ = m.store.Update(func(s *PersistedState) { s.OwnerUserID = "owner" })
	m.StartIfPaired()
	defer m.Stop()
	until := time.Now().Add(3 * time.Second)
	for m.store.Get().UpdatesBuf != "seen" {
		if time.Now().After(until) {
			t.Fatal("poll timeout")
		}
		time.Sleep(time.Millisecond)
	}
	if b.starts.Load() != 1 || b.lastRunID != "b" {
		t.Fatal("poll reordered selection")
	}
	m.handleInboundMessage(m.Binding(), message(12, "stranger", "bad"))
	var wg sync.WaitGroup
	for range 12 {
		wg.Add(1)
		go func() { defer wg.Done(); m.handleInboundMessage(m.Binding(), message(12, "owner", "single")) }()
	}
	wg.Wait()
	if b.starts.Load() != 2 || b.lastText != "single" {
		t.Fatal("duplicate delivery or unauthorized deduplication")
	}
}

func TestWeixinInvalidateProjectState(t *testing.T) {
	m, b := makeRouter(t)
	list := issue(m, "列表")
	if !strings.Contains(list, "one/same") || !strings.Contains(list, "two/same") {
		t.Fatal(list)
	}
	issue(m, "切 1")
	issue(m, "订阅")
	issue(m, "最近回复")
	b.approvals = []ApprovalRef{{ID: "unknown"}, {ID: "ok", SessionID: "a"}}
	if len(m.scopedApprovals()) != 1 {
		t.Fatal("unscoped approval")
	}
	m.RefreshAccess(func(dir string) bool { return dir != b.sessions[0].Workdir })
	if s := m.store.Get(); s.ActiveSessionID != "" || len(s.Subscriptions) != 0 || len(m.replies) != 0 || len(m.shortMap) > 0 {
		t.Fatal("stale project state")
	}
	issue(m, "切 1")
	issue(m, "do not send")
	if b.starts.Load() != 0 {
		t.Fatal("revoked number reused")
	}
}

func TestWeixinCompactSwitchAndAmbiguousRecipient(t *testing.T) {
	for _, cmd := range []string{"切换2", "切换 2", "切２", "查看2", "查看 #2", "切换＃２", "切换 # 2"} {
		m, b := makeRouter(t)
		issue(m, "列表")
		issue(m, "切 1")
		issue(m, cmd)
		if b.starts.Load() != 0 || m.store.Get().ActiveSessionID != "b" {
			t.Fatalf("failed switch %q", cmd)
		}
		issue(m, "next")
		if b.starts.Load() != 1 || b.lastRunID != "b" {
			t.Fatal("incorrect recipient")
		}
	}
	for _, cmd := range []string{"切换", "切换二", "切二", "切换##2", "切换 +2", "切换2 或 3", "查看#99", "切2x", "切换项目"} {
		m, b := makeRouter(t)
		issue(m, "列表")
		issue(m, "切 1")
		issue(m, "发送 切换2")
		if b.lastRunID != "a" {
			t.Fatal("literal prompt")
		}
		issue(m, cmd)
		issue(m, "next")
		if b.starts.Load() != 1 || m.store.Get().ActiveSessionID != "" {
			t.Fatalf("ambiguous %q", cmd)
		}
	}
}
func TestWeixinDeepSameNames(t *testing.T) {
	m, b := makeRouter(t)
	b.sessions[0].Workdir = "one/src/same"
	b.sessions[1].Workdir = "two/src/same"
	b.sessions[1].Title = b.sessions[0].Title
	list := issue(m, "列表")
	first, second := sessionProject(b.sessions[0]), sessionProject(b.sessions[1])
	if first == second || !strings.Contains(list, first) || !strings.Contains(list, second) || !strings.Contains(issue(m, "切换1"), first) || !strings.Contains(issue(m, "切换2"), second) {
		t.Fatal(list)
	}
}
