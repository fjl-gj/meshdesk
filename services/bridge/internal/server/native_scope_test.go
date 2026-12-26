package server

import (
	"context"
	"database/sql"
	"encoding/base64"
	"encoding/json"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/discovery"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/messaging"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/store"
)

func seedNativeRoot(t *testing.T, root, name, workdir string) {
	t.Helper()
	dir := filepath.Join(root, name, "brain", "demo", ".system_generated", "logs")
	if err := os.MkdirAll(dir, 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "transcript.jsonl"), []byte("{\"type\":\"USER_INPUT\",\"content\":\""+name+"\"}\n"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, name, "brain", "demo", "task.md"), []byte(name), 0600); err != nil {
		t.Fatal(err)
	}
	db, err := sql.Open("sqlite", filepath.Join(root, name, "conversation_summaries.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if _, err := db.Exec("CREATE TABLE conversation_summaries(conversation_id, title, workspace_uris, status, last_modified_time, parent_conversation_id, nesting_depth, killed)"); err != nil {
		t.Fatal(err)
	}
	uri, _ := json.Marshal([]string{(&url.URL{Scheme: "file", Path: "/" + strings.TrimPrefix(filepath.ToSlash(workdir), "/")}).String()})
	if _, err := db.Exec("INSERT INTO conversation_summaries VALUES('demo', ?, ?, '', 1700000000, '', 0, 0)", name, string(uri)); err != nil {
		t.Fatal(err)
	}
}

func nativeAPI(t *testing.T, s *Server, method, path string, body any) map[string]any {
	t.Helper()
	ctx := context.WithValue(context.Background(), ctxSharedKey, make([]byte, 32))
	ctx = context.WithValue(ctx, ctxReqAAD, []byte("fixture"))
	payload := httptest.NewRecorder()
	writeEncryptedJSON(payload, httptest.NewRequest("POST", "/", nil).WithContext(ctx), 200, body)
	res := httptest.NewRecorder()
	s.mux.ServeHTTP(res, httptest.NewRequest(method, "/api/v1/sessions/"+path, payload.Body).WithContext(ctx))
	var reply map[string]any
	err := readEncryptedJSON(httptest.NewRequest("POST", "/", res.Body).WithContext(ctx), &reply)
	if err != nil || res.Code != 200 {
		t.Fatalf("API %s %d: %v %v", path, res.Code, err, reply)
	}
	return reply
}

func TestNativeScopeBridgeMergeAndPermissions(t *testing.T) {
	s, _, a, b, _ := newPolicyFixture(t)
	root := t.TempDir()
	s.brainDir = filepath.Join(root, "antigravity", "brain")
	seedNativeRoot(t, root, "antigravity-cli", a)
	resolve := func() any { return nativeAPI(t, s, "GET", "agy_demo?limit=1&resolveOnly=1", nil)["canonicalSessionId"] }
	if got := resolve(); got != "agy_~cli~demo" {
		t.Fatalf("wrong upgraded native ID: %v", got)
	}
	cli, err := s.store.CreateSession("antigravity", "created", a, "", store.SessionOptions{OriginForm: "cli"})
	if err != nil {
		t.Fatal(err)
	}
	if err = s.store.SetRemoteSessionID(cli.ID, "demo"); err != nil {
		t.Fatal(err)
	}
	if d, ok := s.loadAnySession("agy_demo"); !ok || d.ID != cli.ID || d.OriginForm != "cli" {
		t.Fatalf("unique alias %+v", d)
	}
	if got := resolve(); got != cli.ID {
		t.Fatalf("wrong upgraded bridge ID: %v", got)
	}
	seedNativeRoot(t, root, "antigravity", b)
	foreign, err := s.store.CreateSession("antigravity", "client", a, "", store.SessionOptions{OriginForm: "desktop"})
	if err != nil {
		t.Fatal(err)
	}
	request := newDetachedRun(foreign.ID, "", "", func() {})
	request.provider, request.dir, request.origin = "antigravity", a, "desktop"
	s.registerRun(request)
	if err := s.bindNativeRun(request, "demo"); err == nil {
		t.Fatal("cross-directory first association accepted")
	}
	s.unregisterRun(request)
	if err := s.store.Delete(foreign.ID); err != nil {
		t.Fatal(err)
	}
	if _, ok := s.loadAnySession("agy_demo"); ok {
		t.Fatal("legacy ambiguity not rejected")
	}
	for _, mobile := range []bool{false, true} {
		if r := policyRequest(s, mobile, "GET", "agy_demo"); r.Code != 409 {
			t.Fatalf("legacy response %d", r.Code)
		}
	}
	if err := s.setAccess(b, "hidden"); err != nil {
		t.Fatal(err)
	}
	rows := s.listMergedSessions()
	if len(rows) != 2 {
		t.Fatalf("merged independent origins: %+v", rows)
	}
	visible := s.visibleSessions(rows)
	if len(visible) != 1 || visible[0].ID != cli.ID || visible[0].OriginForm != "cli" {
		t.Fatalf("wrong scope: %+v", visible)
	}
	for _, id := range []string{cli.ID, "agy_~cli~demo"} {
		file := nativeAPI(t, s, "POST", id+"/artifact", map[string]string{"path": "task.md"})
		if file["dataB64"] != base64.StdEncoding.EncodeToString([]byte("antigravity-cli")) {
			t.Fatalf("wrong artifact: %v", file)
		}
		d, ok := s.loadAnySession(id)
		if !ok || d.ID != cli.ID || d.Workdir != canonicalDir(a) || d.Title != "antigravity-cli" || !s.matchesTurnTarget(d) {
			t.Fatalf("bad CLI resolution: %+v", d)
		}
	}
	backend := &chatBackend{s}
	if _, ok := backend.ResolveSession("agy_~desktop~demo"); ok {
		t.Fatal("hidden desktop history surfaced")
	}
	if _, err := backend.History(messaging.Session{ID: cli.ID, ProviderID: "antigravity", Workdir: a, OriginForm: "desktop"}, 1, false); err == nil {
		t.Fatal("cross-origin history")
	}
	for _, mobile := range []bool{false, true} {
		if r := policyRequest(s, mobile, "GET", "agy_~cli~demo"); r.Code != 200 {
			t.Fatalf("~ route failed: %d", r.Code)
		}
		if r := policyRequest(s, mobile, "GET", "agy_~desktop~demo"); r.Code != 403 {
			t.Fatalf("hidden route returned %d", r.Code)
		}
	}
}

func TestNativeBindingsClaimOnceAndShareOnlyRealThreads(t *testing.T) {
	s, _, a, _, _ := newPolicyFixture(t)
	s.brainDir = filepath.Join(t.TempDir(), "antigravity", "brain")
	if runAlias("codex", a, "shared", "cli") != runAlias("codex", a, "shared", "desktop") {
		t.Fatal("shared Codex split by launch program")
	}
	if runAlias("antigravity", a, "shared", "cli") == runAlias("antigravity", a, "shared", "desktop") {
		t.Fatal("independent roots share execution lock")
	}
	makeRun := func(p, origin string) *detachedRun {
		sess, err := s.store.CreateSession(p, "test", a, "", store.SessionOptions{OriginForm: origin})
		if err != nil {
			t.Fatal(err)
		}
		r := newDetachedRun(sess.ID, "", "", func() {})
		r.dir, r.provider, r.origin = a, p, origin
		s.registerRun(r)
		return r
	}
	one, two := makeRun("codex", "cli"), makeRun("codex", "desktop")
	results := make(chan *detachedRun, 2)
	for _, r := range []*detachedRun{one, two} {
		go func(r *detachedRun) {
			if err := s.bindNativeRun(r, "raw"); err == nil {
				results <- r
			} else {
				results <- nil
			}
		}(r)
	}
	winner, other := <-results, <-results
	if winner == nil {
		winner, other = other, winner
	}
	if winner == nil || other != nil {
		t.Fatal("expected one winning claim")
	}
	loser := one
	if winner == one {
		loser = two
	}
	if st, _ := s.store.Get(loser.id); st.RemoteSessionID != "" {
		t.Fatal("failed claim persisted")
	}
	if s.bindNativeRun(winner, "raw") != nil || s.bindNativeRun(winner, "moved") == nil {
		t.Fatal("retargeted native mapping")
	}
	if s.store.AppendAssistantMessage(loser.id, "wrong", "raw", "", nil) == nil {
		t.Fatal("late append hijacked another session")
	}
	if s.store.SetRemoteSessionID(winner.id, "moved") == nil {
		t.Fatal("store accepted retarget")
	}
	s.enqueueTurn(loser.id, QueuedTurn{ID: "queued", provider: "codex", dir: a})
	s.unregisterRun(loser)
	if len(s.listQueue(loser.id)) != 0 || len(s.interrupted[loser.id]) != 1 {
		t.Fatal("uncertain queue can replay")
	}
	s.unregisterRun(winner)
	if s.bindNativeRun(makeRun("codex", "cli"), "raw") == nil {
		t.Fatal("released lock allowed stealing persisted alias")
	}
	for _, origin := range []string{"desktop", "cli"} {
		if err := s.bindNativeRun(makeRun("antigravity", origin), "raw"); err != nil {
			t.Fatal(err)
		}
	}
}

func TestNativeQueueFlushRequiresCurrentOwnedHead(t *testing.T) {
	s, p, a, _, _ := newPolicyFixture(t)
	id := s.store.Create("unit", "queue", a, "").ID
	q := QueuedTurn{ID: "now", Prompt: "current prompt", Source: "mobile", dir: canonicalDir(a), provider: "unit", device: "mine"}
	s.enqueueTurn(id, q)
	for _, mobile := range []bool{false, true} {
		if got := policyRequest(s, mobile, "DELETE", id+"/queue"); got.Code != 409 || len(s.listQueue(id)) != 1 {
			t.Fatal("empty qid cleared later items")
		}
		for _, suffix := range []string{"", "?qid=gone"} {
			if got := policyRequest(s, mobile, "POST", id+"/queue/flush"+suffix); got.Code != 409 {
				t.Fatalf("stale flush accepted: %d", got.Code)
			}
		}
	}
	if err := s.setAccess(a, "chat"); err != nil {
		t.Fatal(err)
	}
	if got := policyRequest(s, false, "POST", id+"/queue/flush?qid=now"); got.Code != 409 || len(s.listQueue(id)) != 1 {
		t.Fatal("chat-only desktop could flush a phone queue")
	}
	if s.advanceQueue(id, &taskActor{device: "other"}, "now") || len(s.listQueue(id)) != 1 {
		t.Fatal("another device flushed the queue")
	}
	if !s.advanceQueue(id, &taskActor{device: "mine"}, "now") {
		t.Fatal("owner could not flush")
	}
	select {
	case prompt := <-p.started:
		if prompt != "current prompt" {
			t.Fatal(prompt)
		}
	case <-time.After(3 * time.Second):
		t.Fatal("queued prompt not started")
	}
	p.release <- struct{}{}
	for deadline := time.Now().Add(3 * time.Second); s.getRun(id, "") != nil; {
		if time.Now().After(deadline) {
			t.Fatal("queue run did not finish")
		}
		time.Sleep(10 * time.Millisecond)
	}
}

type scopedOriginAgent struct{ *orderedAgent }

func (*scopedOriginAgent) Info() provider.ProviderInfo {
	return provider.ProviderInfo{ID: "unit", Name: "test", Available: true, HasCLI: true, HasDesktop: true}
}

func TestNativeNewSessionSourceContract(t *testing.T) {
	s, p, a, _, _ := newPolicyFixture(t)
	s.registry.Register(&scopedOriginAgent{p})
	b := &chatBackend{s}
	for _, form := range []string{"desktop", "cli"} {
		ref, err := b.CreateSessionWithOrigin("unit", a, "session", form)
		if err != nil {
			t.Fatal(err)
		}
		st, ok := s.store.Get(ref.ID)
		if !ok || st.OriginForm != form || ref.OriginForm != form {
			t.Fatal("source not persisted")
		}
		ref.OriginForm = "wrong"
		if _, err := b.StartTurn(context.Background(), ref, "not authorized"); err == nil {
			t.Fatal("stale source executed")
		}
	}
	s.registry.Register(p)
	for _, form := range []string{"desktop", "unsupported"} {
		if _, err := s.sessionOrigin("unit", form); err == nil {
			t.Fatal("unavailable source silently changed")
		}
	}
	if _, err := discovery.AntigravitySessionDir(t.TempDir(), "~cli~../escape"); err == nil {
		t.Fatal("unsafe legacy path")
	}
}
