package weixinbot

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"sync"
	"testing"
)

type fakeBackend struct {
	mu        sync.Mutex
	sessions  []SessionRef
	approvals []ApprovalRef
	decided   map[string]bool
	lastRunID string
	lastText  string
	stoppedID string
}

func (f *fakeBackend) DeviceName() string { return "TestStudioPC" }
func (f *fakeBackend) ListSessions() []SessionRef {
	f.mu.Lock()
	defer f.mu.Unlock()
	return append([]SessionRef(nil), f.sessions...)
}
func (f *fakeBackend) ListProviders() []string { return []string{"codex", "claude"} }
func (f *fakeBackend) CreateSession(providerID, workdir, title string) (SessionRef, error) {
	ref := SessionRef{ID: "sess-new", ProviderID: providerID, Workdir: workdir, Title: title, CanChat: true}
	f.mu.Lock()
	f.sessions = append([]SessionRef{ref}, f.sessions...)
	f.mu.Unlock()
	return ref, nil
}
func (f *fakeBackend) RunTurn(_ context.Context, sessionID, prompt string) (string, bool, error) {
	f.mu.Lock()
	f.lastRunID = sessionID
	f.lastText = prompt
	f.mu.Unlock()
	return "已完成：" + prompt, false, nil
}
func (f *fakeBackend) StopSession(sessionID string) bool {
	f.mu.Lock()
	f.stoppedID = sessionID
	f.mu.Unlock()
	return true
}
func (f *fakeBackend) ListApprovals() []ApprovalRef {
	f.mu.Lock()
	defer f.mu.Unlock()
	return append([]ApprovalRef(nil), f.approvals...)
}
func (f *fakeBackend) DecideApproval(id string, approve bool) (ApprovalRef, bool) {
	f.mu.Lock()
	defer f.mu.Unlock()
	for i, a := range f.approvals {
		if a.ID == id {
			if f.decided == nil {
				f.decided = make(map[string]bool)
			}
			f.decided[id] = approve
			f.approvals = append(f.approvals[:i], f.approvals[i+1:]...)
			return a, true
		}
	}
	return ApprovalRef{}, false
}
func (f *fakeBackend) EmitEvent(string, string, string) {}

func TestClientHeadersAndSendMessage(t *testing.T) {
	var gotAuthType, gotAuth, gotUIN string
	var gotBody map[string]any
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		gotAuthType = r.Header.Get("AuthorizationType")
		gotAuth = r.Header.Get("Authorization")
		gotUIN = r.Header.Get("X-WECHAT-UIN")
		_ = json.NewDecoder(r.Body).Decode(&gotBody)
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"message_id":12345}`))
	}))
	defer ts.Close()

	cli := NewClient(ts.URL)
	err := cli.SendMessage(context.Background(), ts.URL, "tok-xyz", "u1@im.wechat", "ctx-1", "hello")
	if err != nil {
		t.Fatalf("SendMessage failed: %v", err)
	}
	if gotAuthType != "ilink_bot_token" || gotAuth != "Bearer tok-xyz" || gotUIN == "" {
		t.Fatalf("unexpected headers: authType=%q auth=%q uin=%q", gotAuthType, gotAuth, gotUIN)
	}
	msgObj, ok := gotBody["msg"].(map[string]any)
	if !ok || msgObj["to_user_id"] != "u1@im.wechat" || msgObj["context_token"] != "ctx-1" {
		t.Fatalf("unexpected payload: %+v", gotBody)
	}
	if _, ok := gotBody["base_info"].(map[string]any); !ok {
		t.Fatalf("missing base_info in payload: %+v", gotBody)
	}
}

func TestRoutingOwnerLockDedupAndApprovals(t *testing.T) {
	var sent []string
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if strings.HasSuffix(r.URL.Path, "/sendmessage") {
			var body struct {
				Msg struct {
					ItemList []MsgItem `json:"item_list"`
				} `json:"msg"`
			}
			_ = json.NewDecoder(r.Body).Decode(&body)
			if len(body.Msg.ItemList) > 0 && body.Msg.ItemList[0].TextItem != nil {
				sent = append(sent, body.Msg.ItemList[0].TextItem.Text)
			}
		}
		_, _ = w.Write([]byte(`{"message_id":1}`))
	}))
	defer ts.Close()

	bk := &fakeBackend{
		sessions: []SessionRef{
			{ID: "s1", ProviderID: "codex", ProjectName: "meshdesk", Title: "修复断连", CanChat: true},
			{ID: "s2", ProviderID: "claude", ProjectName: "api", Title: "接口优化", CanChat: true},
		},
		approvals: []ApprovalRef{
			{ID: "apr_1", ProviderID: "codex", Reason: "高危命令1", Command: "rm -rf build"},
			{ID: "apr_2", ProviderID: "claude", Reason: "高危命令2", Command: "git push -f"},
		},
	}
	mgr := NewManager(filepath.Join(t.TempDir(), "wx.json"), bk)
	mgr.SetClient(NewClient(ts.URL))
	_ = mgr.store.Save(PersistedState{
		BotToken:    "tok",
		ILinkBotID:  "bot123456789",
		OwnerUserID: "owner@im.wechat",
		BaseURL:     ts.URL,
	})

	mkMsg := func(id int64, from, text string) InboundMsg {
		return InboundMsg{
			MessageID:    id,
			FromUserID:   from,
			MessageType:  1,
			ContextToken: "ctx-a",
			ItemList:     []MsgItem{{Type: 1, TextItem: &TextItem{Text: text}}},
		}
	}

	// 1. Non-owner message must be ignored.
	mgr.handleInboundMessage(context.Background(), mkMsg(100, "stranger@im.wechat", "列表"))
	if len(sent) != 0 {
		t.Fatalf("stranger message should be ignored, got %d replies", len(sent))
	}

	// 2. Unset session refuses to guess and prompts list.
	mgr.handleInboundMessage(context.Background(), mkMsg(101, "owner@im.wechat", "帮我跑测试"))
	if len(sent) != 1 || !strings.Contains(sent[0], "请先锁定一个会话") || !strings.Contains(sent[0], "[1]") {
		t.Fatalf("expected session guard prompt, got: %v", sent)
	}

	// 3. Duplicate message_id ignored.
	mgr.handleInboundMessage(context.Background(), mkMsg(101, "owner@im.wechat", "帮我跑测试"))
	if len(sent) != 1 {
		t.Fatalf("duplicate message_id should be ignored, got %d replies", len(sent))
	}

	// 4. Switch to [2] and send natural language.
	mgr.handleInboundMessage(context.Background(), mkMsg(102, "owner@im.wechat", "切 2"))
	mgr.handleInboundMessage(context.Background(), mkMsg(103, "owner@im.wechat", "跑单测"))
	if bk.lastRunID != "s2" || bk.lastText != "跑单测" {
		t.Fatalf("expected run on s2, got id=%q text=%q", bk.lastRunID, bk.lastText)
	}
	if !strings.Contains(sent[len(sent)-1], "📍 [TestStudioPC · claude · 接口优化]") {
		t.Fatalf("missing context header in reply: %q", sent[len(sent)-1])
	}

	// 5. The owner must use a code from a delivered notice.
	mgr.handleInboundMessage(context.Background(), mkMsg(104, "owner@im.wechat", "y"))
	if !strings.Contains(sent[len(sent)-1], "请带编号回复") {
		t.Fatalf("expected multi-approval disambiguation prompt, got: %q", sent[len(sent)-1])
	}
	mgr.handleInboundMessage(context.Background(), mkMsg(105, "owner@im.wechat", "审批"))
	codes := shownCodes(sent[len(sent)-1])
	if len(codes) != 2 {
		t.Fatal("both approvals should have codes")
	}
	mgr.handleInboundMessage(context.Background(), mkMsg(106, "owner@im.wechat", "y "+codes[1]))
	if !bk.decided["apr_2"] || !strings.Contains(sent[len(sent)-1], "已放行审批 #"+codes[1]) {
		t.Fatalf("expected apr_2 approved, decided=%v reply=%q", bk.decided, sent[len(sent)-1])
	}
	// 6. A single approval still requires the precise code.
	mgr.handleInboundMessage(context.Background(), mkMsg(107, "owner@im.wechat", "n"))
	if len(bk.decided) != 1 {
		t.Fatal("bare reply was accepted")
	}
	mgr.handleInboundMessage(context.Background(), mkMsg(108, "owner@im.wechat", "n "+codes[0]))
	if v, ok := bk.decided["apr_1"]; !ok || v {
		t.Fatalf("expected apr_1 denied, decided=%v", bk.decided)
	}
}
