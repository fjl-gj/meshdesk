package weixinbot

import (
	"context"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
)

func TestWeixinDeliveryGatesRouting(t *testing.T) {
	m, b := makeRouter(t)
	var reject atomic.Int64
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch reject.Swap(0) {
		case 1:
			http.Error(w, "down", 503)
		case 2:
			fmt.Fprint(w, `{"ret":-1,"errcode":123}`)
		default:
			fmt.Fprint(w, `{"ret":0}`)
		}
	}))
	defer server.Close()
	m.SetClient(NewClient(server.URL))
	if err := m.store.Save(PersistedState{OwnerUserID: "owner", BotToken: "fixture", BaseURL: server.URL}); err != nil {
		t.Fatal(err)
	}
	var id int64
	send := func(text string) {
		id++
		m.handleInboundMessage(context.Background(), InboundMsg{MessageID: id, MessageType: 1, FromUserID: "owner", ItemList: []MsgItem{{Type: 1, TextItem: &TextItem{Text: text}}}})
	}
	for _, code := range []int64{1, 2} {
		send("列表")
		reject.Store(code)
		send("搜索 second")
		send("#1 old")
		send("停止 1")
		send("切 1")
		send("must not run")
		if b.starts.Load() != 0 || b.stoppedID != "" || m.store.Get().ActiveSessionID != "" {
			t.Fatal("an undelivered list changed the recipient")
		}
		send("列表")
		send("切 1")
		reject.Store(code)
		send("切 2")
		send("must not run")
		if b.starts.Load() != 0 || m.store.Get().ActiveSessionID != "" {
			t.Fatal("failed selection left a recipient armed")
		}
	}
	send("列表")
	send("搜索 second")
	send("#1 old")
	send("#2 correct")
	if b.starts.Load() != 1 || b.lastRunID != "b" || b.lastText != "correct" {
		t.Fatal("number changed across search")
	}
}

type stopFixture struct {
	*liveFixture
	stops []string
}

func (b *stopFixture) StopWeixin(ctx context.Context, r SessionRef, queue bool) bool {
	b.stops = append(b.stops, fmt.Sprintf("%s-%s-%t", r.ID, r.RunID, queue))
	return true
}

func TestWeixinChatControlCommands(t *testing.T) {
	m, b := makeRouter(t)
	b.sessions[0].Access, b.sessions[0].RunID = "chat", "job"
	backend := &stopFixture{liveFixture: b}
	m.backend = backend
	for _, cmd := range []string{"列表", "切 1", "停止2", "取消任务", "清空队列", "停止全部", "停止 2 或 3", "/unsupported", "#1 停止全部"} {
		issue(m, cmd)
	}
	if b.starts.Load() != 0 || strings.Join(backend.stops, ",") != "b--false,a-job-false,a-job-true" {
		t.Fatalf("misrouted control word %v", backend.stops)
	}
	b.sessions[0].RunID = "successor"
	issue(m, "停止1")
	issue(m, "#1 停止")
	if len(backend.stops) != 3 {
		t.Fatal("a stale list stopped the successor")
	}
	issue(m, "发送 停止")
	if b.starts.Load() != 1 || b.lastText != "停止" {
		t.Fatal("lost explicit literal")
	}
	issue(m, "新建 codex")
	if m.store.Get().ActiveWorkdir != "one/same" {
		t.Fatal("implicit directory did not follow selected project")
	}
}

type aliasFixture struct{ *liveFixture }

func (f *aliasFixture) ResolveSession(id string) (SessionRef, bool) {
	if id == "native" {
		id = "a"
	}
	return f.liveFixture.ResolveSession(id)
}
func TestWeixinNativeAliasKeepsApprovalAndArchive(t *testing.T) {
	m, b := makeRouter(t)
	m.backend = &aliasFixture{b}
	b.approvals = []ApprovalRef{{ID: "request", SessionID: "a"}}
	if err := m.store.Save(PersistedState{ActiveSessionID: "native", ActiveProvider: "codex", ActiveWorkdir: "one/same"}); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(issue(m, "审批"), "A1") || m.store.Get().ActiveSessionID != "a" {
		t.Fatal("approval did not follow alias")
	}
	issue(m, "最近回复")
	if !strings.Contains(issue(m, "全文"), "history-a") {
		t.Fatal("reply archive did not follow alias")
	}
}
