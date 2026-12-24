package server

import (
	"context"
	"encoding/json"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/e2ee"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/store"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

type orderedAgent struct {
	started chan string
	release chan struct{}
}

func (*orderedAgent) ID() string { return "unit" }
func (*orderedAgent) Info() provider.ProviderInfo {
	return provider.ProviderInfo{ID: "unit", Name: "Demo", Available: true}
}
func (p *orderedAgent) RunTurn(ctx context.Context, r provider.TurnRequest, emit func(provider.StreamEvent)) (provider.TurnResult, error) {
	p.started <- r.Prompt
	select {
	case <-ctx.Done():
		return provider.TurnResult{}, ctx.Err()
	case <-p.release:
	}
	return provider.TurnResult{AssistantText: "result-" + r.Prompt}, nil
}
func newPolicyFixture(t *testing.T) (*Server, *orderedAgent, string, string, string) {
	t.Helper()
	root := t.TempDir()
	a, b, out := filepath.Join(root, "team-a", "conload"), filepath.Join(root, "team-b", "conload"), filepath.Join(root, "unlisted")
	for _, d := range []string{a, b, out} {
		if err := os.MkdirAll(d, 0700); err != nil {
			t.Fatal(err)
		}
	}
	st, err := store.NewSessionStore(filepath.Join(root, "sessions.json"))
	if err != nil {
		t.Fatal(err)
	}
	p := &orderedAgent{make(chan string, 8), make(chan struct{}, 8)}
	s := &Server{store: st, registry: provider.NewRegistry(p), allowedDirs: []string{filepath.Dir(a), a, b}, mux: http.NewServeMux(), accessPath: filepath.Join(root, "project_access.json"), activeRuns: map[string]int{}}
	s.routes()
	return s, p, a, b, out
}
func policyRequest(s *Server, mobile bool, method, path string) *httptest.ResponseRecorder {
	prefix := "/local/sessions/"
	if mobile {
		prefix = "/api/v1/sessions/"
	}
	r := httptest.NewRequest(method, prefix+path, nil)
	w := httptest.NewRecorder()
	if mobile {
		ctx := context.WithValue(r.Context(), ctxSharedKey, make([]byte, 32))
		ctx = context.WithValue(ctx, ctxReqAAD, []byte("fixture"))
		s.mux.ServeHTTP(w, r.WithContext(ctx))
	} else {
		s.handleLocalSessionsRoute(w, r)
	}
	return w
}

func TestProjectScopeAllChannels(t *testing.T) {
	s, _, a, b, out := newPolicyFixture(t)
	first := s.store.Create("unit", "first-private", a, "")
	second := s.store.Create("unit", "second-private", b, "")
	other := s.store.Create("unit", "outside-private", out, "")
	if err := s.store.AppendMessage(first.ID, "assistant", "secret-first", ""); err != nil {
		t.Fatal(err)
	}
	wx := &serverWeixinBackend{s}
	for _, level := range []string{"hidden", "view", "chat", "control"} {
		if err := s.setAccess(a, level); err != nil {
			t.Fatal(err)
		}
		ref, visible := wx.ResolveSession(first.ID)
		if visible != (level != "hidden") || ref.CanChat != (level == "chat" || level == "control") {
			t.Fatalf("WeChat at %s: %+v", level, ref)
		}
		if _, err := s.projectDir(filepath.Join(a, "src"), control); (err == nil) != (level == "control") {
			t.Fatal("nested project did not shadow parent")
		}
		if _, err := s.projectDir(b, control); err != nil {
			t.Fatal("same name different directory affected")
		}
		for _, mobile := range []bool{false, true} {
			get := policyRequest(s, mobile, "GET", first.ID)
			if (get.Code == 200) != (level != "hidden") {
				t.Fatalf("GET %s mobile=%v: %d", level, mobile, get.Code)
			}
			if mobile && get.Code == 200 {
				var env e2ee.Envelope
				if json.Unmarshal(get.Body.Bytes(), &env) != nil {
					t.Fatal("invalid encrypted response")
				}
				raw, err := e2ee.Decrypt(make([]byte, 32), env, []byte("fixture"))
				if err != nil || !strings.Contains(string(raw), `"projectAccess":"`+level+`"`) {
					t.Fatalf("missing level %s", level)
				}
			}
			if got := policyRequest(s, mobile, "POST", first.ID+"/cancel"); (got.Code == 200) != (level == "control") {
				t.Fatalf("cancel level %s: %d", level, got.Code)
			}
			if level != "control" {
				for _, path := range []string{"git/status", "git/diff"} {
					method := "GET"
					if path == "git/diff" {
						method = "POST"
					}
					if got := policyRequest(s, mobile, method, first.ID+"/"+path); got.Code != 403 {
						t.Fatalf("%s: %s %d", level, path, got.Code)
					}
				}
			}
			if level == "view" || level == "hidden" {
				for _, action := range []string{"messages", "queue/flush", "git/commit", "upload"} {
					if got := policyRequest(s, mobile, "POST", first.ID+"/"+action); got.Code != 403 {
						t.Fatalf("%s %s denied with %d", level, action, got.Code)
					}
				}
			}
			if policyRequest(s, mobile, "GET", second.ID).Code != 200 {
				t.Fatal("unrelated project blocked")
			}
			if policyRequest(s, mobile, "GET", other.ID).Code != 403 {
				t.Fatal("outside project readable")
			}
		}
		listing := wx.ListSessions()
		for _, r := range listing {
			if r.ID == first.ID && level == "hidden" {
				t.Fatal("hidden project listed")
			}
			if r.ID == other.ID && (r.Workdir != "" || r.CanChat || strings.Contains(r.Title, "private")) {
				t.Fatalf("outside metadata: %+v", r)
			}
		}
	}
	if err := s.setAccess(a, "view"); err != nil {
		t.Fatal(err)
	}
	clone := &Server{allowedDirs: s.getAllowedDirs()}
	clone.loadAccessLocked(s.accessPath)
	if _, a := clone.policy().resolve(a); a != view {
		t.Fatal("access not restored after restart")
	}
	if _, err := s.newProjectDir("", chat); err == nil {
		t.Fatal("guessed first project")
	}
	if _, err := s.projectDir("", view); err == nil {
		t.Fatal("missing working directory inherited a project")
	}
	outside, _ := wx.ResolveSession(other.ID)
	if _, err := wx.History(outside, 1, true); err == nil {
		t.Fatal("outside history")
	}
}

func TestProjectQueueRevocationAndRouting(t *testing.T) {
	s, agent, a, b, _ := newPolicyFixture(t)
	id := s.store.Create("unit", "turns", a, "").ID
	other := s.store.Create("unit", "other", b, "").ID
	_ = s.store.SetRemoteSessionID(id, "overlap")
	_ = s.store.SetRemoteSessionID(other, "overlap")
	dispatch := func(id, text, source string) bool {
		d, _ := s.loadAnySession(id)
		_, queued, _ := s.dispatchOrEnqueueTurn(id, d, agent, d.Workdir, text, "", "", source)
		return queued
	}
	expect := func(want string) {
		select {
		case got := <-agent.started:
			if got != want {
				t.Fatalf("got %q, want %q", got, want)
			}
		case <-time.After(3 * time.Second):
			resolved, err := s.projectDir(a, chat)
			s.mu.RLock()
			defer s.mu.RUnlock()
			t.Fatalf("timeout %s: active=%d queue=%d recent=%+v root=%q canonical=%q err=%v", want, len(s.runs), len(s.queues[id]), s.recentRuns, a, resolved, err)
		}
	}
	if dispatch(id, "a", "desktop") {
		t.Fatal("initial dispatch queued")
	}
	expect("a")
	if !dispatch(id, "b", "mobile") || !dispatch(id, "c", "weixin") {
		t.Fatal("concurrent turn bypassed queue")
	}
	if s.getRun(other, runAlias("unit", b, "overlap")) != nil {
		t.Fatal("duplicate native id crossed project")
	}
	if (&serverWeixinBackend{s}).StopSession(other) {
		t.Fatal("wrong session stopped")
	}
	agent.release <- struct{}{}
	expect("b")
	agent.release <- struct{}{}
	expect("c")
	if !dispatch(id, "must not run", "mobile") {
		t.Fatal("missing queue")
	}
	if err := s.setAccess(a, "view"); err != nil {
		t.Fatal(err)
	}
	waitRunEnd(t, s, id)
	if len(s.listQueue(id)) != 0 {
		t.Fatal("revoked queue retained")
	}
	if _, err := s.projectDir(b, control); err != nil {
		t.Fatal(err)
	}
	if dispatch(other, "independent", "desktop") {
		t.Fatal("wrong project busy")
	}
	expect("independent")
	agent.release <- struct{}{}
	waitRunEnd(t, s, other)
}
func waitRunEnd(t *testing.T, s *Server, id string) {
	t.Helper()
	timeout := time.Now().Add(3 * time.Second)
	for s.getRun(id, "") != nil {
		if time.Now().After(timeout) {
			t.Fatal("run did not end")
		}
		time.Sleep(time.Millisecond)
	}
}
func TestProjectApprovalSingleWinner(t *testing.T) {
	s, _, a, _, _ := newPolicyFixture(t)
	sess := s.store.Create("unit", "approval", a, "")
	id := "one-approval"
	broker := s.approvals()
	w := &approvalWaiter{item: PendingApproval{ID: id, SessionID: sess.ID, ExpiresAt: time.Now().Add(time.Minute)}, ch: make(chan bool, 1)}
	broker.pending[id] = w
	var wg sync.WaitGroup
	winners := make(chan bool, 24)
	for i := range 24 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			if _, ok := s.authorizedDecision(id, i%2 == 0); ok {
				winners <- true
			}
		}()
	}
	wg.Wait()
	if len(winners) != 1 || len(w.ch) != 1 {
		t.Fatal("multiple approval decisions")
	}
	if err := s.setAccess(a, "chat"); err != nil {
		t.Fatal(err)
	}
	if ok, err := s.requestApproval(context.Background(), provider.ApprovalPrompt{SessionID: sess.ID}); err == nil || ok {
		t.Fatal("chat-only approval accepted")
	}
}

func TestProjectGatewayBinding(t *testing.T) {
	s, _, a, b, _ := newPolicyFixture(t)
	fake := &fakeGatewayProvider{id: "dsh"}
	s.registry = provider.NewRegistry(fake)
	call := func(dir string) int {
		req := httptest.NewRequest(http.MethodPost, "/local/v1/chat/completions", strings.NewReader(`{"model":"dsh/fast","permission_mode":"coding","session_key":"shared","messages":[{"role":"user","content":"test"}]}`))
		req.Header.Set("X-MeshDesk-Workdir", dir)
		rec := httptest.NewRecorder()
		s.handleOpenAIChatCompletions(rec, req)
		return rec.Code
	}
	if call("") != 403 {
		t.Fatal("ambiguous gateway default")
	}
	if call(a) != 200 || call(b) != 409 || fake.turnSeq != 1 {
		t.Fatal("cross-project gateway key reused")
	}
	if err := s.setAccess(a, "chat"); err != nil {
		t.Fatal(err)
	}
	if call(a) != 200 || fake.lastReq.PermissionMode != "readonly" || fake.lastReq.RemoteSessionID == "" {
		t.Fatal("session mode or identity changed")
	}
	if err := s.setAccess(a, "view"); err != nil {
		t.Fatal(err)
	}
	if call(a) != 403 {
		t.Fatal("gateway message after revoke")
	}
}
