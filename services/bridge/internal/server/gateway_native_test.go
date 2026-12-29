package server

import (
	"context"
	"database/sql"
	"encoding/json"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
)

func TestProjectGatewayNativeBusy(t *testing.T) {
	provider.SetProviderPrefsPath(filepath.Join(t.TempDir(), "prefs.json"))
	t.Cleanup(func() { provider.SetProviderPrefsPath("") })
	f := &gatewayAGY{fakeGatewayProvider{id: "antigravity"}}
	dir := canonicalDir(t.TempDir())
	s := New("test", []string{dir}, "test", nil, provider.NewRegistry(f), nil)
	s.brainDir = filepath.Join(t.TempDir(), "antigravity", "brain")
	if c := gatewayRequest(t.Context(), s, "antigravity", dir, "same", "readonly", "desktop", false); c != 200 {
		t.Fatal(c)
	}
	raw := s.gwSessions["same"].RemoteSessionID
	alias := runAlias("antigravity", dir, raw, "desktop")
	r := newDetachedRun("studio-owner", alias, "write", func() {})
	r.dir, r.required, r.provider, r.origin = dir, control, "antigravity", "desktop"
	if ok, _ := s.tryRegisterRunOrEnqueue(r, nil); !ok {
		t.Fatal("registration")
	}
	defer s.unregisterRun(r)
	drop, ok := s.acquireWriter(t.Context(), r)
	if !ok {
		t.Fatal("acquire")
	}
	defer drop()
	ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
	defer cancel()
	c := gatewayRequest(ctx, s, "antigravity", dir, "same", "readonly", "", false)
	if c != 409 || f.turnSeq != 1 {
		t.Errorf("same native thread admitted in gateway while Studio still running, code=%d remoteID=%s origin=%s mode=%s", c, f.lastReq.RemoteSessionID, f.lastReq.OriginForm, f.lastReq.PermissionMode)
	}
}

type gatewayHoldingAGY struct {
	gatewayAGY
	started chan struct{}
}

func (f *gatewayHoldingAGY) RunTurn(ctx context.Context, req provider.TurnRequest, emit func(provider.StreamEvent)) (provider.TurnResult, error) {
	emit(provider.StreamEvent{Type: "session", RemoteSessionID: "thread"})
	close(f.started)
	<-ctx.Done()
	return provider.TurnResult{}, ctx.Err()
}

func TestProjectGatewayLiveClaimAndRelease(t *testing.T) {
	provider.SetProviderPrefsPath(filepath.Join(t.TempDir(), "prefs.json"))
	t.Cleanup(func() { provider.SetProviderPrefsPath("") })
	f := &gatewayHoldingAGY{gatewayAGY: gatewayAGY{fakeGatewayProvider{id: "antigravity"}}, started: make(chan struct{})}
	dir := canonicalDir(t.TempDir())
	s := New("test", []string{dir}, "test", nil, provider.NewRegistry(f), nil)
	s.brainDir = filepath.Join(t.TempDir(), "antigravity", "brain")
	s.gwSessions["another-key"] = gatewaySessionEntry{ProviderID: "antigravity", RemoteSessionID: "thread", Workdir: dir, OriginForm: "desktop"}
	ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
	defer cancel()
	done := make(chan int, 1)
	go func() { done <- gatewayRequest(ctx, s, "antigravity", dir, "first", "readonly", "desktop", true) }()
	select {
	case <-f.started:
	case <-ctx.Done():
		t.Fatal("stream never started")
	}
	if c := gatewayRequest(ctx, s, "antigravity", dir, "another-key", "readonly", "", false); c != 409 {
		t.Fatal("another gateway key entered live native session", c)
	}
	start := func(raw, origin string) bool {
		r := newDetachedRun("studio", runAlias("antigravity", dir, raw, origin), "", func() {})
		r.dir, r.provider, r.origin, r.nativeID = dir, "antigravity", origin, raw
		ok, _ := s.tryRegisterRunOrEnqueue(r, nil)
		if ok {
			s.unregisterRun(r)
		}
		return ok
	}
	if start("thread", "desktop") || !start("thread", "cli") || !start("other", "desktop") {
		t.Fatal("gateway ownership must be limited to its native session and origin")
	}
	cancel()
	select {
	case <-done:
	case <-time.After(5 * time.Second):
		t.Fatal("cancelled stream did not exit")
	}
	if !start("thread", "desktop") {
		t.Fatal("native session still busy after cancellation")
	}
}

func TestProjectGatewayIndexCatchup(t *testing.T) {
	provider.SetProviderPrefsPath(filepath.Join(t.TempDir(), "prefs.json"))
	t.Cleanup(func() { provider.SetProviderPrefsPath("") })
	root, dir := t.TempDir(), canonicalDir(t.TempDir())
	f := &gatewayAGY{fakeGatewayProvider{id: "antigravity"}}
	s := New("test", []string{dir}, "test", nil, provider.NewRegistry(f), nil)
	s.brainDir = filepath.Join(root, "antigravity", "brain")
	old := gatewaySessionEntry{ProviderID: "antigravity", RemoteSessionID: "old", Workdir: dir}
	s.gwSessions["first"] = old
	call := func(key string) int {
		return gatewayRequest(t.Context(), s, "antigravity", dir, key, "readonly", "", false)
	}
	p := filepath.Join(root, "antigravity-cli", "brain", "old", ".system_generated", "logs")
	if err := os.MkdirAll(p, 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(p, "transcript.jsonl"), []byte("{}\n"), 0600); err != nil {
		t.Fatal(err)
	}
	if c := call("first"); c != 200 {
		t.Fatal(c)
	}
	// Queue a stream while metadata is still missing. The index appears
	// during the wait; the queued request must observe the new project.
	release, ok := s.acquireWriter(t.Context(), &detachedRun{dir: dir})
	if !ok {
		t.Fatal("setup writer")
	}
	ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
	defer cancel()
	waiting := make(chan int, 1)
	go func() { waiting <- gatewayRequest(ctx, s, "antigravity", dir, "first", "coding", "", true) }()
	waitGatewayQueue(t, s, func() bool { return len(s.writers) == 2 })
	db, err := sql.Open("sqlite", filepath.Join(root, "antigravity-cli", "conversation_summaries.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if _, err := db.Exec("CREATE TABLE conversation_summaries(conversation_id,title,workspace_uris,status,last_modified_time,parent_conversation_id,nesting_depth,killed)"); err != nil {
		t.Fatal(err)
	}
	other := &url.URL{Scheme: "file", Path: "/" + strings.TrimPrefix(filepath.ToSlash(t.TempDir()), "/")}
	uris, _ := json.Marshal([]string{other.String()})
	if _, err := db.Exec("INSERT INTO conversation_summaries VALUES ('old', '', ?, '', 1, '', 0, 0)", string(uris)); err != nil {
		t.Fatal(err)
	}
	release()
	if c := <-waiting; c != 409 || f.turnSeq != 1 {
		t.Fatal("queued stream ignored index catch-up", c)
	}
	s.gwSessions["control"] = old
	if c := call("control"); c != 409 {
		t.Fatal("negative control", c)
	}
	if c := call("first"); c != 409 || f.turnSeq != 1 {
		t.Errorf("migrated key ignored discovered project conflict, code=%d provider turns=%d, control code=409", c, f.turnSeq)
	}
	same := &url.URL{Scheme: "file", Path: "/" + strings.TrimPrefix(filepath.ToSlash(dir), "/")}
	uris, _ = json.Marshal([]string{same.String()})
	if _, err := db.Exec("UPDATE conversation_summaries SET workspace_uris=?", string(uris)); err != nil {
		t.Fatal(err)
	}
	if c := call("first"); c != 200 || f.turnSeq != 2 || f.lastReq.OriginForm != "cli" {
		t.Fatal("matching workspace could not resume original binding", c)
	}
}
