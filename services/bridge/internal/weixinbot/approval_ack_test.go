package weixinbot

import (
	"context"
	"fmt"
	"net/http"
	"net/http/httptest"
	"sync"
	"testing"
	"time"
)

func TestWeixinApprovalLateAckAfterSwitch(t *testing.T) {
	m, b := makeRouter(t)
	entered, release, done := make(chan struct{}), make(chan struct{}), make(chan struct{})
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		close(entered)
		<-release
		fmt.Fprint(w, `{"ret":0}`)
	}))
	defer srv.Close()
	unblock := sync.OnceFunc(func() { close(release) })
	defer unblock()
	m.SetClient(NewClient(srv.URL))
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	m.binding, m.pollCancel = ctx, cancel
	if err := m.store.Save(PersistedState{BotToken: "fixture", OwnerUserID: "owner", LastContextToken: "ctx", BaseURL: srv.URL}); err != nil {
		t.Fatal(err)
	}
	issue(m, "列表")
	issue(m, "切 1")
	a := ApprovalRef{ID: "req", SessionID: "a", ProviderID: "codex"}
	b.approvals = []ApprovalRef{a}
	go func() { m.NotifyApproval(a); close(done) }()
	select {
	case <-entered:
	case <-time.After(5 * time.Second):
		t.Fatal("approval not sent")
	}
	m.routeMu.Lock()
	code := m.aprCodes["req"].code
	m.routeMu.Unlock()
	issue(m, "切 2")
	issue(m, "切 1")
	unblock()
	select {
	case <-done:
	case <-time.After(5 * time.Second):
		t.Fatal("approval delivery stalled")
	}
	issue(m, "y "+code)
	if len(b.decided) > 0 {
		t.Fatal("delayed acknowledgment revived approval")
	}
	next := shownCodes(issue(m, "审批"))[0]
	issue(m, "y "+next)
	if !b.decided["req"] {
		t.Fatal("new approval did not work")
	}
}
