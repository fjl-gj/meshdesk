package telegrambot

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/messaging"
	"github.com/zalando/go-keyring"
)

type backend struct {
	rows    []messaging.Session
	jobs    []*Job
	creates int
}

func (b *backend) DeviceName() string                { return "workstation" }
func (b *backend) ListProviders() []string           { return []string{"agent"} }
func (b *backend) ListSessions() []messaging.Session { return b.rows }
func (b *backend) Projects() []Project {
	return []Project{{"a", "same", "control"}, {"b", "same", "control"}}
}
func (b *backend) Access(d string) string {
	if d == "a" || d == "b" {
		return "control"
	}
	return "hidden"
}
func (b *backend) ResolveSession(id string) (messaging.Session, bool) {
	for _, s := range b.rows {
		if s.ID == id {
			return s, true
		}
	}
	return messaging.Session{}, false
}
func (b *backend) CreateSession(p, d, title string) (messaging.Session, error) {
	b.creates++
	s := messaging.Session{ProviderID: p, ID: fmt.Sprint("new", b.creates), Workdir: d, Access: "chat", CanChat: true, Title: title}
	b.rows = append(b.rows, s)
	return s, nil
}
func (b *backend) History(s messaging.Session, n int, last bool) (string, error) {
	return "history-" + s.ID, nil
}
func (b *backend) StartTelegram(j *Job, prompt string) (bool, error) {
	b.jobs = append(b.jobs, j)
	return len(b.jobs) > 1, nil
}

type wire struct {
	Method string
	Edit   int64  `json:"message_id"`
	Text   string `json:"text"`
	Thread int64  `json:"message_thread_id"`
	Chat   int64  `json:"chat_id"`
	Markup struct {
		Rows keyboard `json:"inline_keyboard"`
	} `json:"reply_markup"`
}
type sendBarrier struct{ entered, release chan struct{} }
type harness struct {
	offline        atomic.Bool
	stall          atomic.Pointer[sendBarrier]
	failSend       atomic.Bool
	mu             sync.Mutex
	messages       []wire
	next           int64
	m              *Manager
	c              *connection
	b              *backend
	updates        chan []update
	topics         atomic.Bool
	noSidebar      atomic.Bool
	ignoreEnable   atomic.Bool
	rejectEnable   atomic.Bool
	settingsWrites atomic.Int32
}

func (h *harness) serve(w http.ResponseWriter, r *http.Request) {
	if filepath.Base(r.URL.Path) == "setMySettings" {
		h.settingsWrites.Add(1)
		var body params
		if r.Method != http.MethodPost || json.NewDecoder(r.Body).Decode(&body) != nil || len(body) != 2 || body["has_topics_enabled"] != true || body["has_topic_sidebar"] != true {
			http.Error(w, "unexpected bot settings", 400)
			return
		}
		if h.rejectEnable.Load() {
			w.WriteHeader(http.StatusNotFound)
			_ = json.NewEncoder(w).Encode(params{"ok": false, "error_code": 404})
			return
		}
		if !h.ignoreEnable.Load() {
			h.topics.Store(true)
			h.noSidebar.Store(false)
		}
		_ = json.NewEncoder(w).Encode(params{"ok": true, "result": true})
		return
	}
	var in wire
	if json.NewDecoder(r.Body).Decode(&in) != nil {
		w.WriteHeader(400)
		return
	}
	in.Method = filepath.Base(r.URL.Path)
	var res any = true
	switch in.Method {
	case "getMe":
		res = user{ID: 55555, Username: "FixtureBot", Bot: true, Topics: h.topics.Load(), Sidebar: h.topics.Load() && !h.noSidebar.Load()}
	case "getWebhookInfo":
		res = params{"url": ""}
	case "getUpdates":
		select {
		case <-r.Context().Done():
			return
		case res = <-h.updates:
		}
	case "createForumTopic", "sendMessage", "editMessageText":
		if h.offline.Load() || h.failSend.Swap(false) {
			w.WriteHeader(http.StatusServiceUnavailable)
			_ = json.NewEncoder(w).Encode(params{"ok": false, "error_code": 503})
			return
		}
		if gate := h.stall.Swap(nil); gate != nil {
			close(gate.entered)
			<-gate.release
		}
		h.mu.Lock()
		h.next++
		h.messages = append(h.messages, in)
		if in.Method == "createForumTopic" {
			res = params{"message_thread_id": h.next}
		} else {
			res = params{"message_id": h.next, "message_thread_id": in.Thread, "chat": params{"id": in.Chat}}
		}
		h.mu.Unlock()
	}
	_ = json.NewEncoder(w).Encode(params{"ok": true, "result": res})
}
func (h *harness) log() []wire {
	h.mu.Lock()
	defer h.mu.Unlock()
	return append([]wire(nil), h.messages...)
}
func incoming(id, thread int64, text string) update {
	msg := &message{ID: id, Thread: thread, Text: text, Date: time.Now().Unix(), From: user{ID: 12345, Username: "owner"}}
	msg.Chat.Type = "private"
	msg.Chat.ID = 12345
	return update{ID: id, Message: msg}
}
func pressed(id, thread int64, data string) update {
	msg := incoming(id, thread, "").Message
	msg.From = user{ID: 55555, Bot: true}
	return update{ID: id, Callback: &callback{ID: number(id), From: user{ID: 12345}, Data: data, Message: *msg}}
}
func waitFor(t *testing.T, ok func() bool) {
	t.Helper()
	for end := time.Now().Add(3 * time.Second); !ok(); time.Sleep(time.Millisecond) {
		if time.Now().After(end) {
			t.Fatal("wait timed out")
		}
	}
}
func newHarness(t *testing.T) *harness {
	t.Helper()
	keyring.MockInit()
	t.Cleanup(keyring.MockRestore)
	h := &harness{b: &backend{}, updates: make(chan []update, 4)}
	for _, id := range []string{"a", "b", "outside"} {
		h.b.rows = append(h.b.rows, messaging.Session{ID: id, ProviderID: "agent", Workdir: id, ProjectName: "same", Title: "same", Access: "control", CanChat: true})
	}
	server := httptest.NewServer(http.HandlerFunc(h.serve))
	t.Cleanup(server.Close)
	h.m = New(filepath.Join(t.TempDir(), "telegram.json"), "host", h.b)
	m := h.m
	t.Cleanup(m.Stop)
	m.makeClient = func(token, proxy string) (*client, error) {
		return &client{http: server.Client(), endpoint: server.URL + "/"}, nil
	}
	return h
}
func paired(t *testing.T, topics bool) *harness {
	t.Helper()
	h := newHarness(t)
	h.topics.Store(true)
	m := h.m
	cfg := Settings{Dirs: []string{"a", "b"}, Level: "chat", Topics: topics, Success: true, Failure: true, Approval: true, Progress: true, Language: "en"}
	secret := "55555:" + strings.Repeat("sample", 6)
	if err := m.Begin(context.Background(), secret, "", cfg); err != nil {
		t.Fatal(err)
	}
	h.c = m.active.Load()
	st := m.Status()
	if st.State != "waiting" || !strings.HasPrefix(st.QR, "data:image/png;base64,") {
		t.Fatal("missing QR")
	}
	_, code, _ := strings.Cut(st.Link, "?start=")
	wrong := incoming(1, 0, "/start "+code)
	wrong.Message.Chat.Type = "group"
	h.updates <- []update{wrong, incoming(2, 0, "/start bad"), incoming(3, 0, "/start "+code)}
	// Confirm changes the revision and can invalidate a pending wire call.
	// Observe the confirmation notice before expecting two delivered messages.
	waitFor(t, func() bool { return len(h.log()) > 0 && m.Status().State == "confirm" })
	st = m.Status()
	if st.Link != "" || st.Candidate == "" || m.Confirm("stale") == nil {
		t.Fatal("binding nonce not enforced")
	}
	if err := m.Confirm(st.Candidate); err != nil {
		t.Fatal(err)
	}
	waitFor(t, func() bool { return len(h.log()) >= 2 })
	if h.settingsWrites.Load() != 0 {
		t.Fatal("changed settings for an already capable bot")
	}
	b, err := os.ReadFile(m.file)
	if err != nil || strings.Contains(string(b), secret) || strings.Contains(string(b), code) {
		t.Fatal("credential leaked or state missing")
	}
	if m.Status().State != "connected" || m.Confirm(st.Candidate) == nil {
		t.Fatal("confirmation was reusable")
	}
	return h
}
func (h *harness) button(t *testing.T, th int64, a action) string {
	t.Helper()
	h.m.mu.Lock()
	defer h.m.mu.Unlock()
	data := h.m.button(th, "fixture", a).Data
	if len(data) > 64 || strings.Contains(data, "/") {
		t.Fatal("invalid callback")
	}
	return data
}
func (h *harness) open(t *testing.T, id int64, s messaging.Session) int64 {
	t.Helper()
	key := h.button(t, 0, action{kind: "open", target: target(s)})
	if err := h.m.process(h.c, pressed(id, 0, key)); err != nil {
		t.Fatal(err)
	}
	h.m.mu.Lock()
	defer h.m.mu.Unlock()
	return h.m.threadOf(target(s))
}
func TestTelegramTopicsConcurrencyAndRevocation(t *testing.T) {
	h := paired(t, true)
	m, c := h.m, h.c
	a, b := h.open(t, 4, h.b.rows[0]), h.open(t, 5, h.b.rows[1])
	if a == 0 || b == 0 || a == b || h.open(t, 6, h.b.rows[0]) != a {
		t.Fatal("topic not stable")
	}
	for i, thread := range []int64{a, b} {
		var wg sync.WaitGroup
		for range 10 {
			wg.Add(1)
			go func() { defer wg.Done(); _ = m.process(c, incoming(int64(7+i), thread, "work")) }()
		}
		wg.Wait()
	}
	if len(h.b.jobs) != 2 || h.b.jobs[0].Target.ID != "a" || h.b.jobs[1].Target.ID != "b" {
		t.Fatal("wrong target or duplicate execution")
	}
	first, second := h.b.jobs[0], h.b.jobs[1]
	m.Notify(second, "run-b", "telegram", "succeeded", "only-B")
	m.Notify(first, "run-a", "telegram", "approval", "token=exposed")
	m.Notify(first, "run-a", "telegram", "succeeded", "only-A\npassword: do-not-send")
	got := map[string]int64{}
	for _, v := range h.log() {
		if strings.Contains(v.Text, "exposed") || strings.Contains(v.Text, "do-not-send") {
			t.Fatal("leak")
		}
		for _, key := range []string{"only-A", "only-B", "Approval needed"} {
			if strings.Contains(v.Text, key) {
				got[key] = v.Thread
			}
		}
	}
	if got["only-A"] != a || got["only-B"] != b || got["Approval needed"] != a {
		t.Fatalf("incorrect routing: %v", got)
	}
	m.Revoke(func(d string) bool { return d == "b" })
	if first.Grant.Context.Err() == nil || second.Grant.Context.Err() != nil {
		t.Fatal("revoked wrong job")
	}
	before := len(h.log())
	m.Notify(first, "run-a", "telegram", "succeeded", "late")
	if len(h.log()) != before {
		t.Fatal("late answer after revoke")
	}
	waitFor(t, func() bool { return len(m.Status().Settings.Dirs) == 1 })
	if err := m.Disconnect(m.Status().Revision); err != nil {
		t.Fatal(err)
	}
	m.Notify(second, "run-b", "telegram", "succeeded", "late")
	_ = m.process(c, incoming(10, b, "no"))
	if len(h.log()) != before || len(h.b.jobs) != 2 || second.Grant.Context.Err() == nil {
		t.Fatal("old binding still live")
	}
	if _, err := os.Stat(m.file); !os.IsNotExist(err) {
		t.Fatal("state not removed")
	}
}
func TestTelegramPrivateOwnerCallbacksAndFallback(t *testing.T) {
	h := paired(t, false)
	m, c := h.m, h.c
	h.open(t, 4, h.b.rows[0])
	for i := 5; i <= 11; i++ {
		u := incoming(int64(i), 0, "ignored")
		switch i {
		case 5:
			u.Message.Chat.Type = "supergroup"
		case 6:
			u.Message.From.ID = 77
			u.Message.Chat.ID = 77
		case 7:
			u.Message.From.Bot = true
		case 8:
			u.Message.Date -= 600
		case 9:
			u.Message.Thread = 77
		case 10:
			u.Message.Forward = json.RawMessage("{}")
		case 11:
			u.Message.Reply = &struct {
				ID int64 `json:"message_id"`
			}{918}
		}
		_ = m.process(c, u)
	}
	if len(h.b.jobs) != 0 {
		t.Fatal("invalid messages started work")
	}
	_ = m.process(c, incoming(12, 0, "ok"))
	h.open(t, 13, h.b.rows[1])
	_ = m.process(c, incoming(14, 0, "ok"))
	if len(h.b.jobs) != 2 || h.b.jobs[0].Target.ID != "a" || h.b.jobs[1].Target.ID != "b" {
		t.Fatal("wrong private target")
	}
	button := h.button(t, 0, action{kind: "create", target: Target{Dir: "a"}, arg: "agent"})
	bad := pressed(15, 0, button)
	bad.Callback.From.ID = 99
	_ = m.process(c, bad)
	_ = m.process(c, pressed(16, 92, button))
	if h.b.creates != 0 {
		t.Fatal("foreign callback")
	}
	_ = m.process(c, pressed(17, 0, button))
	_ = m.process(c, pressed(18, 0, button))
	if h.b.creates != 1 {
		t.Fatal("callback replay")
	}
	stale := h.button(t, 0, action{kind: "open", target: target(h.b.rows[0])})
	h.b.rows[0].Workdir = "b"
	_ = m.process(c, pressed(19, 0, stale))
	_ = m.process(c, incoming(20, 0, "must not fall through"))
	if len(h.b.jobs) != 2 {
		t.Fatal("failed switch used previous session")
	}
}
func TestTelegramSubscriptionsAndSettings(t *testing.T) {
	h := paired(t, false)
	m, c := h.m, h.c
	h.open(t, 4, h.b.rows[0])
	before := m.Observe(target(h.b.rows[0]))
	_ = m.process(c, incoming(5, 0, "/subscribe"))
	after := m.Observe(target(h.b.rows[0]))
	n := len(h.log())
	m.Notify(before, "earlier", "desktop", "succeeded", "never")
	m.Notify(after, "later", "mobile", "succeeded", "never")
	log := h.log()
	if len(log) != n+1 || strings.Contains(log[n].Text, "never") || !strings.Contains(log[n].Text, "mobile") {
		t.Fatal("subscription leaked content or crossed subscription boundary")
	}
	st := m.Status()
	cfg := st.Settings
	cfg.Level = "view"
	if m.Configure(st.Revision, cfg, false) != nil || m.Configure(st.Revision, cfg, false) == nil {
		t.Fatal("settings revision not enforced")
	}
	if after.Grant.Context.Err() == nil {
		t.Fatal("old permission still live")
	}
	h.open(t, 6, h.b.rows[0])
	_ = m.process(c, incoming(7, 0, "no"))
	_ = m.process(c, incoming(8, 0, "/history"))
	if len(h.b.jobs) != 0 || !strings.Contains(h.log()[len(h.log())-1].Text, "history-a") {
		t.Fatal("view was not read-only")
	}
	cfg.Dirs = []string{"outside"}
	if m.Configure(m.Status().Revision, cfg, false) == nil {
		t.Fatal("unknown project accepted")
	}
}
func TestTelegramStorageRestartAndFailedCursor(t *testing.T) {
	h := paired(t, true)
	th := h.open(t, 4, h.b.rows[0])
	_ = h.m.process(h.c, incoming(5, th, "once"))
	h.m.Stop()
	restored := New(h.m.file, "host", h.b)
	defer restored.Stop()
	if restored.state.Offset != 6 || restored.threadOf(target(h.b.rows[0])) != th {
		t.Fatal("lost cursor or topic")
	}
	c := restored.active.Load()
	if c == nil {
		t.Fatal("missing restored binding")
	}
	if err := restored.process(c, incoming(5, th, "again")); err != nil {
		t.Fatal(err)
	}
	restored.file = filepath.Join(t.TempDir(), "absent", "telegram.json")
	if restored.process(c, incoming(6, th, "no")) == nil || restored.state.Offset != 6 || len(h.b.jobs) != 1 {
		t.Fatal("side effects before cursor persisted")
	}
}
func TestTelegramClientDiagnostics(t *testing.T) {
	token := "123456:" + strings.Repeat("a", 32)
	if _, err := newClient(token, "http://user:pass@proxy"); err == nil {
		t.Fatal("proxy credentials accepted")
	}
	c, err := newClient(token, "")
	if err != nil {
		t.Fatal(err)
	}
	c.endpoint = "http://127.0.0.1:0/" + token + "/"
	if err = c.call(context.Background(), "getMe", params{}, nil); !errors.Is(err, errNetwork) || strings.Contains(err.Error(), token) {
		t.Fatal("token exposed")
	}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/getMe" {
			fmt.Fprint(w, `{"ok":true,"result":{"id":555,"is_bot":true,"username":"DemoBot"}}`)
			return
		}
		fmt.Fprint(w, `{"ok":true,"result":{"url":"https://example.org/hook"}}`)
	}))
	defer srv.Close()
	c.endpoint = srv.URL + "/"
	if _, err = c.probe(context.Background()); err == nil || err.Error() != "webhook" {
		t.Fatal("existing webhook was ignored")
	}
}

func TestTelegramRebindAndTopicReset(t *testing.T) {
	h := paired(t, true)
	m, c := h.m, h.c
	th := h.open(t, 4, h.b.rows[0])
	_ = m.process(c, incoming(5, th, "original"))
	first := h.b.jobs[0]
	m.Progress(first, time.Minute, 2)
	log := h.log()
	if !strings.Contains(log[len(log)-1].Text, "2 tool calls") {
		t.Fatal("progress not edited")
	}
	st := m.Status()
	if err := m.Configure(st.Revision, st.Settings, true); err != nil {
		t.Fatal(err)
	}
	if first.Grant.Context.Err() == nil {
		t.Fatal("reset left old grant live")
	}
	_ = m.process(c, incoming(6, th, "deleted"))
	if len(h.b.jobs) != 1 {
		t.Fatal("retired topic still accepted input")
	}
	th2 := h.open(t, 7, h.b.rows[0])
	if th2 == 0 || th2 == th {
		t.Fatal("topic not recreated")
	}
	_ = m.process(c, incoming(8, th2, "work"))
	old := h.b.jobs[1]
	if err := m.Disconnect(m.Status().Revision); err != nil {
		t.Fatal(err)
	}
	if err := m.Begin(context.Background(), "fixture", "", st.Settings); err != nil {
		t.Fatal(err)
	}
	_, code, _ := strings.Cut(m.Status().Link, "?start=")
	u := incoming(9, 0, "/start "+code)
	u.Message.From.ID = 7799
	u.Message.Chat.ID = 7799
	h.updates <- []update{u}
	waitFor(t, func() bool { return m.Status().State == "confirm" })
	if err := m.Confirm(m.Status().Candidate); err != nil {
		t.Fatal(err)
	}
	if m.Capture("a") == old.Grant {
		t.Fatal("reused prior grant")
	}
	m.Notify(old, "old-run", "telegram", "succeeded", "old-secret")
	_ = m.process(c, incoming(10, th2, "ignored"))
	for _, v := range h.log() {
		if strings.Contains(v.Text, "old-secret") {
			t.Fatal("leaked to replacement owner")
		}
	}
	if len(h.b.jobs) != 2 {
		t.Fatal("old poller was accepted")
	}
}

func TestTelegramRetryAndConflict(t *testing.T) {
	var count atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if count.Add(1) == 1 {
			fmt.Fprint(w, `{"ok":false,"error_code":429,"parameters":{"retry_after":1}}`)
			return
		}
		fmt.Fprint(w, `{"ok":false,"error_code":409,"description":"untrusted"}`)
	}))
	defer server.Close()
	c := &client{http: server.Client(), endpoint: server.URL + "/"}
	if err := c.call(context.Background(), "getUpdates", params{}, nil); err != errConflict || count.Load() != 2 {
		t.Fatalf("retry: %v", err)
	}
}

func TestTelegramMenuToAnswer(t *testing.T) {
	h := paired(t, true)
	m, c := h.m, h.c
	click := func(id int64, match string) {
		t.Helper()
		log := h.log()
		for _, row := range log[len(log)-1].Markup.Rows {
			for _, btn := range row {
				if strings.Contains(btn.Text, match) {
					if err := m.process(c, pressed(id, 0, btn.Data)); err != nil {
						t.Fatal(err)
					}
					return
				}
			}
		}
		t.Fatalf("button %q missing", match)
	}
	click(4, "Projects")
	click(5, "1 · a")
	click(6, "New session")
	click(7, "agent")
	if h.b.creates != 1 {
		t.Fatal("session not created")
	}
	th := m.threadOf(target(h.b.rows[3]))
	if th == 0 {
		t.Fatal("no topic")
	}
	_ = m.process(c, incoming(8, th, "hello"))
	j := h.b.jobs[0]
	m.Notify(j, "run-id", "telegram", "succeeded", strings.Repeat("界", 1602)+"tail")
	logs := h.log()
	last := logs[len(logs)-1]
	if last.Thread != th || len(last.Markup.Rows) != 2 {
		t.Fatal("unpaged or wrong thread")
	}
	_ = m.process(c, pressed(9, th, last.Markup.Rows[1][0].Data))
	logs = h.log()
	if !strings.HasSuffix(logs[len(logs)-1].Text, "tail") {
		t.Fatal("lost page")
	}
	m.Notify(j, "run-id", "telegram", "approval", "stale")
	if len(h.log()) != len(logs) {
		t.Fatal("late approval after terminal state")
	}
}

func TestTelegramFailedReceiptSurvivesRestartWithoutReplayingPrompt(t *testing.T) {
	h := paired(t, true)
	th := h.open(t, 4, h.b.rows[0])
	h.failSend.Store(true)
	if err := h.m.process(h.c, incoming(10, th, "sensitive fixture prompt")); err != nil {
		t.Fatal(err)
	}
	if len(h.b.jobs) != 0 {
		t.Fatal("executed without an acknowledgement")
	}
	h.m.Stop()
	raw, err := os.ReadFile(h.m.file)
	if err != nil || strings.Contains(string(raw), "sensitive fixture prompt") {
		t.Fatal("bad receipt data")
	}
	m := New(h.m.file, "host", h.b)
	defer m.Stop()
	c := m.active.Load()
	if c == nil || len(m.state.Receipts) != 1 || m.state.Receipts[0].Uncertain || m.state.Offset != 11 {
		t.Fatal("receipt and cursor not committed together")
	}
	c.api = h.c.api
	m.retryReceipts(c)
	n := len(h.log())
	if n == 0 || !strings.Contains(h.log()[n-1].Text, "Not started") || h.log()[n-1].Thread != th {
		t.Fatal("outcome missing")
	}
	m.retryReceipts(c)
	if err := m.process(c, incoming(10, th, "duplicate")); err != nil || len(h.log()) != n || len(h.b.jobs) != 0 {
		t.Fatal("replayed user task or notice")
	}
	m.state.Receipts = []*receipt{{ID: "unknown", Uncertain: true, Thread: th}}
	m.retryReceipts(c)
	if !strings.Contains(h.log()[n].Text, "unconfirmed") || len(h.b.jobs) != 0 {
		t.Fatal("uncertain result was retried")
	}
}

func TestTelegramBlockedSendDoesNotBlockLocalDisconnect(t *testing.T) {
	for _, cmd := range []string{"/menu", "task"} {
		h := paired(t, false)
		h.open(t, 4, h.b.rows[0])
		grant := h.m.Capture("a")
		revision := h.m.Status().Revision
		gate := &sendBarrier{make(chan struct{}), make(chan struct{})}
		defer close(gate.release)
		h.stall.Store(gate)
		done := make(chan error, 1)
		go func() { done <- h.m.process(h.c, incoming(10, 0, cmd)) }()
		select {
		case <-gate.entered:
		case <-time.After(3 * time.Second):
			t.Fatal("no send")
		}
		local := make(chan error, 1)
		go func() {
			if err := h.m.SetStudioLanguage("zh"); err != nil {
				local <- err
				return
			}
			local <- h.m.Disconnect(revision)
		}()
		select {
		case err := <-local:
			if err != nil {
				t.Fatal(err)
			}
		case <-time.After(2 * time.Second):
			t.Fatal("network blocked local revocation")
		}
		if grant.Context.Err() == nil || h.m.Status().State != "idle" {
			t.Fatal("old grant still live")
		}
		select {
		case <-done:
		case <-time.After(2 * time.Second):
			t.Fatal("send did not cancel")
		}
		if len(h.b.jobs) != 0 {
			t.Fatal("disconnected task started")
		}
	}
}
