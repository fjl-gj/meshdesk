package weixinbot

import (
	"context"
	"net/http"
	"net/http/httptest"
	"regexp"
	"strings"
	"testing"
	"time"
)

var approvalCodePattern = regexp.MustCompile("#(A[A-Z0-9]+)")

func shownCodes(text string) []string {
	var codes []string
	for _, m := range approvalCodePattern.FindAllStringSubmatch(text, -1) {
		codes = append(codes, m[1])
	}
	return codes
}

func TestWeixinApprovalRequiresCurrentDisplay(t *testing.T) {
	first, old := makeRouter(t)
	issue(first, "列表")
	issue(first, "切 1")
	old.approvals = []ApprovalRef{{ID: "before", SessionID: "a"}}
	codes := shownCodes(issue(first, "审批"))
	if len(codes) != 1 {
		t.Fatal("missing original code")
	}
	next, b := makeRouter(t)
	issue(next, "列表")
	issue(next, "切 1")
	b.approvals = []ApprovalRef{{ID: "after", SessionID: "a"}}
	issue(next, "y "+codes[0])
	issue(next, "y after")
	issue(next, "y")
	if len(b.decided) != 0 || len(next.aprCodes) != 0 {
		t.Fatal("confirmation approved or numbered an unseen request")
	}
	shown := shownCodes(issue(next, "审批"))
	if len(shown) != 1 || shown[0] == codes[0] {
		t.Fatal("reused code across restart")
	}
	issue(next, "y "+codes[0])
	issue(next, "y "+shown[0]+" extra")
	if len(b.decided) != 0 {
		t.Fatal("unexpected target selected")
	}
	issue(next, "n #"+strings.ToLower(shown[0]))
	if value, ok := b.decided["after"]; !ok || value {
		t.Fatal("explicit rejection lost")
	}
	b.approvals = []ApprovalRef{{ID: "later", SessionID: "a"}}
	issue(next, "y "+shown[0])
	if len(b.decided) != 1 {
		t.Fatal("duplicate accepted for a successor")
	}
}

func TestWeixinApprovalFailedDelivery(t *testing.T) {
	m, b := makeRouter(t)
	b.approvals = []ApprovalRef{{ID: "request", SessionID: "a"}}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { http.Error(w, "offline", 503) }))
	defer srv.Close()
	if err := m.store.Save(PersistedState{BotToken: "fixture", OwnerUserID: "owner", BaseURL: srv.URL, ActiveSessionID: "a", ActiveProvider: "codex", ActiveWorkdir: "one/same"}); err != nil {
		t.Fatal(err)
	}
	m.SetClient(NewClient(srv.URL))
	m.handleInboundMessage(context.Background(), InboundMsg{MessageID: 1, FromUserID: "owner", MessageType: 1, ContextToken: "ctx", ItemList: []MsgItem{{Type: 1, TextItem: &TextItem{Text: "审批"}}}})
	if len(m.aprCodes) == 0 {
		t.Fatal("test did not generate an approval notice")
	}
	issue(m, "y "+m.aprCodes["request"].code)
	if len(b.decided) > 0 {
		t.Fatal("failed delivery armed approval")
	}
}

func TestWeixinApprovalBoundToSelection(t *testing.T) {
	m, b := makeRouter(t)
	issue(m, "列表")
	issue(m, "切 1")
	b.approvals = []ApprovalRef{
		{ID: "other", SessionID: "a", ProviderID: "antigravity", Title: "other provider"},
		{ID: "current", SessionID: "a", ProviderID: "codex"},
	}
	status := issue(m, "状态")
	codes := shownCodes(status)
	if len(codes) != 1 || strings.Contains(status, "other provider") {
		t.Fatal("revealed another provider's approval")
	}
	issue(m, "切 2")
	issue(m, "切 1")
	issue(m, "y "+codes[0])
	if len(b.decided) > 0 {
		t.Fatal("selection change retained an old code")
	}
}

func TestWeixinApprovalExpiryAndRevocation(t *testing.T) {
	m, b := makeRouter(t)
	issue(m, "列表")
	issue(m, "切 1")
	b.approvals = []ApprovalRef{{ID: "request", SessionID: "a"}}
	first := shownCodes(issue(m, "审批"))[0]
	m.aprCodes["request"].expires = time.Now().Add(-time.Second)
	issue(m, "y "+first)
	next := shownCodes(issue(m, "审批"))[0]
	if first == next {
		t.Fatal("expired code reused")
	}
	m.RefreshAccess(func(string) bool { return true })
	issue(m, "y "+next)
	if len(b.decided) != 0 {
		t.Fatal("revocation or expiry ignored")
	}
	var late approvalDelivery
	text := m.approvalStatus(&late)
	before := shownCodes(text)[0]
	m.Stop()
	late.markDelivered()
	issue(m, "y "+before)
	if len(b.decided) != 0 {
		t.Fatal("late delivery rearmed approval")
	}
}
