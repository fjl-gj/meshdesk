package server

import (
	"bytes"
	"context"
	"net/http/httptest"
	"path/filepath"
	"testing"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/security"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/telegrambot"
)

func TestTelegramLocalOnlyAndProjectVisibility(t *testing.T) {
	s, _, a, b, out := newPolicyFixture(t)
	s.localToken = generateLocalToken()
	root := t.TempDir()
	var err error
	s.auth, err = security.NewAuthManager(filepath.Join(root, "auth.json"))
	if err != nil {
		t.Fatal(err)
	}
	s.InitTelegramBot(root)
	defer s.StopTelegramBot()
	if err = s.setAccess(b, "hidden"); err != nil {
		t.Fatal(err)
	}
	s.store.Create("unit", "private", out, "")
	for _, tc := range []struct {
		ip, token, method, path, body string
		want                          int
	}{
		{"127.0.0.1", "", "GET", "status", "", 403},
		{"127.0.0.1", "", "GET", "status?token=" + s.LocalToken(), "", 403},
		{"192.0.2.1", s.LocalToken(), "GET", "status", "", 403},
		{"127.0.0.1", s.LocalToken(), "GET", "status", "", 200},
		{"127.0.0.1", "", "POST", "language", `{"language":"en"}`, 403},
		{"192.0.2.1", s.LocalToken(), "POST", "language", `{"language":"en"}`, 403},
		{"127.0.0.1", s.LocalToken(), "POST", "language", `{"language":"auto"}`, 400},
		{"127.0.0.1", s.LocalToken(), "POST", "language", `{"language":"zh"}`, 204},
		{"127.0.0.1", s.LocalToken(), "POST", "bind", `{"token":"secret","settings":{"level":"control","dirs":["no"]}}`, 400},
		{"127.0.0.1", s.LocalToken(), "POST", "confirm", `{"candidate":"stale"}`, 400},
		{"127.0.0.1", s.LocalToken(), "POST", "settings", `{"settings":{"level":"admin"}}`, 400},
		{"127.0.0.1", s.LocalToken(), "POST", "decide", `{}`, 404},
	} {
		req := httptest.NewRequest(tc.method, "http://127.0.0.1:7890/local/telegram/"+tc.path, bytes.NewBufferString(tc.body))
		req.RemoteAddr = tc.ip + ":4444"
		req.Header.Set("X-MeshDesk-Local-Token", tc.token)
		w := httptest.NewRecorder()
		s.ServeHTTP(w, req)
		if w.Code != tc.want || bytes.Contains(w.Body.Bytes(), []byte("secret")) {
			t.Fatalf("%s: %d", tc.path, w.Code)
		}
		if tc.want == 200 && w.Header().Get("Cache-Control") != "no-store" {
			t.Fatal("cacheable binding response")
		}
	}
	projects := s.tgBot.Status().Projects
	found := false
	for _, p := range projects {
		if pathKey(p.Dir) == pathKey(canonicalDir(a)) {
			found = true
		}
		if pathKey(p.Dir) == pathKey(canonicalDir(b)) || pathKey(p.Dir) == pathKey(canonicalDir(out)) {
			t.Fatal("hidden workspace exposed")
		}
	}
	if !found {
		t.Fatalf("missing visible project %q in %v", canonicalDir(a), projects)
	}
}

type modeAgent struct {
	orderedAgent
	requests chan provider.TurnRequest
}

func (p *modeAgent) RunTurn(ctx context.Context, r provider.TurnRequest, emit func(provider.StreamEvent)) (provider.TurnResult, error) {
	p.requests <- r
	return p.orderedAgent.RunTurn(ctx, r, emit)
}

func TestTelegramSharedQueueAndReadOnlyCeiling(t *testing.T) {
	s, agent, a, b, _ := newPolicyFixture(t)
	p := &modeAgent{*agent, make(chan provider.TurnRequest, 8)}
	s.registry = provider.NewRegistry(p)
	s.tgBot = telegrambot.New("", "demo", &chatBackend{s})
	defer s.StopTelegramBot()
	id := s.store.Create("unit", "same", a, "").ID
	other := s.store.Create("unit", "same", b, "").ID
	for _, sid := range []string{id, other} {
		_ = s.store.SetRemoteSessionID(sid, "shared")
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	send := func(sid, source, prompt string, wantQueue bool) {
		d, _ := s.loadAnySession(sid)
		var j *telegrambot.Job
		var bind context.Context
		if source == "telegram" {
			bind = ctx
			j = &telegrambot.Job{Grant: &telegrambot.Grant{Context: ctx}, RequestID: "test-telegram", Target: telegrambot.Target{ID: sid, Provider: "unit", Dir: d.Workdir}}
		}
		_, queued, _ := s.dispatchChatTurn(sid, d, p, d.Workdir, prompt, "", "", source, bind, j)
		if queued != wantQueue {
			t.Fatalf("queue state for %s = %t", prompt, queued)
		}
	}
	expect := func(prompt, mode string) {
		select {
		case req := <-p.requests:
			if req.Prompt != prompt || req.PermissionMode != mode {
				t.Fatalf("got %s mode %q, want %s mode %q", req.Prompt, req.PermissionMode, prompt, mode)
			}
		case <-time.After(4 * time.Second):
			t.Fatal("not started: " + prompt)
		}
	}
	send(id, "desktop", "desktop", false)
	expect("desktop", "")
	send(id, "telegram", "queued", true)
	send(id, "weixin", "weixin", true)
	send(id, "mobile", "mobile", true)
	send(other, "telegram", "parallel", false)
	expect("parallel", "readonly")
	if len(s.listQueue(id)) != 3 || len(s.listQueue(other)) != 0 {
		t.Fatal("crossed projects")
	}
	// Only release the desktop turn. The independent project can finish in either order.
	agent.release <- struct{}{}
	agent.release <- struct{}{}
	expect("queued", "readonly")
	waitRunEnd(t, s, other)
	if ok, _ := s.requestApproval(context.Background(), provider.ApprovalPrompt{SessionID: id, ProviderID: "unit", Command: "write"}); ok {
		t.Fatal("readonly grant approved")
	}
	cancel()
	expect("weixin", "")
	agent.release <- struct{}{}
	expect("mobile", "")
	agent.release <- struct{}{}
	waitRunEnd(t, s, id)
}

func TestTelegramPruneOnlyRevokedOrigin(t *testing.T) {
	s, _, a, _, _ := newPolicyFixture(t)
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	grant := &telegrambot.Grant{Context: ctx}
	for _, item := range []QueuedTurn{
		{Source: "telegram", dir: a, tg: &telegrambot.Job{RequestID: "revoked", Grant: grant}},
		{Source: "desktop", dir: a, tg: &telegrambot.Job{Grant: grant}},
		{Source: "weixin", dir: a},
	} {
		s.enqueueTurn("id", item)
	}
	s.pruneTelegramQueue()
	q := s.listQueue("id")
	if len(q) != 2 || q[0].Source != "desktop" || q[1].Source != "weixin" {
		t.Fatalf("unrelated turn removed: %v", q)
	}
}
