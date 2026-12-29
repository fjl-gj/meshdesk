package server

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
)

type gatewayAGY struct{ fakeGatewayProvider }

func (f *gatewayAGY) Info() provider.ProviderInfo {
	info := f.fakeGatewayProvider.Info()
	info.CLIRuntime.Available, info.DesktopRuntime.Available = true, true
	return info
}

func gatewayRequest(ctx context.Context, s *Server, model, dir, key, mode, origin string, stream bool) int {
	body, _ := json.Marshal(map[string]any{
		"model": model, "workdir": dir, "session_key": key, "permission_mode": mode, "origin_form": origin,
		"stream": stream, "messages": []map[string]string{{"role": "user", "content": "test"}},
	})
	req := httptest.NewRequestWithContext(ctx, http.MethodPost, "/local/v1/chat/completions", bytes.NewReader(body))
	req.Header.Set("X-API-Key", s.getGatewayKey())
	resp := httptest.NewRecorder()
	s.handleOpenAIChatCompletions(resp, req)
	return resp.Code
}

func TestProjectGatewayPinsOriginAcrossRestart(t *testing.T) {
	provider.SetProviderPrefsPath(filepath.Join(t.TempDir(), "prefs.json"))
	t.Cleanup(func() { provider.SetProviderPrefsPath("") })
	for _, source := range []string{"default", "desktop", "cli"} {
		t.Run(source, func(t *testing.T) {
			dir, data := t.TempDir(), t.TempDir()
			f := &gatewayAGY{fakeGatewayProvider{id: "antigravity"}}
			start := func() *Server {
				s := New("host", []string{dir}, "test", nil, provider.NewRegistry(f), nil)
				s.brainDir = filepath.Join(data, "antigravity", "brain")
				s.SetGatewayDataDir(data)
				return s
			}
			s := start()
			requested, origin := source, source
			if source == "default" {
				requested, origin = "", "desktop"
			}
			if code := gatewayRequest(t.Context(), s, "antigravity/fast", dir, "project", "", requested, true); code != 200 || f.lastReq.OriginForm != origin {
				t.Fatalf("initial origin %q, status %d", f.lastReq.OriginForm, code)
			}
			s = start()
			for _, stream := range []bool{false, true} {
				if code := gatewayRequest(t.Context(), s, "antigravity/fast", dir, "project", "", "", stream); code != 200 || f.lastReq.RemoteSessionID != "acp-sess-1" || f.lastReq.OriginForm != origin {
					t.Fatalf("resume stream=%t: %q %q status %d", stream, f.lastReq.OriginForm, f.lastReq.RemoteSessionID, code)
				}
			}
			other := "desktop"
			if origin == other {
				other = "cli"
			}
			if code := gatewayRequest(t.Context(), s, "antigravity/fast", dir, "project", "", other, false); code != 409 || f.turnSeq != 3 {
				t.Fatal("source switch admitted", code)
			}
		})
	}
}

func TestProjectGatewayLegacyAntigravity(t *testing.T) {
	provider.SetProviderPrefsPath(filepath.Join(t.TempDir(), "prefs.json"))
	t.Cleanup(func() { provider.SetProviderPrefsPath("") })
	root, dir := t.TempDir(), t.TempDir()
	f := &gatewayAGY{fakeGatewayProvider{id: "antigravity"}}
	s := New("host", []string{dir}, "test", nil, provider.NewRegistry(f), nil)
	s.brainDir = filepath.Join(root, "antigravity", "brain")
	old := gatewaySessionEntry{ProviderID: "antigravity", RemoteSessionID: "old", Workdir: canonicalDir(dir)}
	s.gwSessions["first"] = old
	call := func(key string) int { return gatewayRequest(t.Context(), s, "antigravity", dir, key, "", "", false) }
	if code := call("first"); code != 409 {
		t.Fatal("unknown legacy origin must be rejected", code)
	}
	writeHistory := func(folder string) {
		p := filepath.Join(root, folder, "brain", "old", ".system_generated", "logs")
		if err := os.MkdirAll(p, 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(p, "transcript.jsonl"), []byte("{}\n"), 0600); err != nil {
			t.Fatal(err)
		}
	}
	writeHistory("antigravity-cli")
	if code := call("first"); code != 200 || f.lastReq.OriginForm != "cli" || f.lastReq.RemoteSessionID != "old" {
		t.Fatal("unique history lost", code)
	}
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
	s.gwSessions["wrong-project"] = old
	if code := call("wrong-project"); code != 409 || f.turnSeq != 1 {
		t.Fatal("legacy history for a different project used", code)
	}
	if _, err := db.Exec("DELETE FROM conversation_summaries"); err != nil {
		t.Fatal(err)
	}
	writeHistory("antigravity")
	if code := call("first"); code != 200 || f.lastReq.OriginForm != "cli" {
		t.Fatal("migrated session did not retain its origin", code)
	}
	s.gwSessions["second"] = old
	if code := call("second"); code != 409 || f.turnSeq != 2 {
		t.Fatal("ambiguous history used", code)
	}
	if code := gatewayRequest(t.Context(), s, "antigravity", dir, "second", "", "cli", false); code != 409 || f.turnSeq != 2 {
		t.Fatal("caller guessed origin for ambiguous history", code)
	}
}

func waitGatewayQueue(t *testing.T, s *Server, ready func() bool) {
	t.Helper()
	until := time.Now().Add(5 * time.Second)
	for {
		s.mu.RLock()
		ok := ready()
		s.mu.RUnlock()
		if ok {
			return
		}
		if time.Now().After(until) {
			t.Fatal("requests did not reach the expected queues")
		}
		time.Sleep(time.Millisecond)
	}
}

func TestProjectGatewayWriteAndRestore(t *testing.T) {
	s, _, a, b, _ := newPolicyFixture(t)
	id := s.store.Create("unit", "test", a, "").ID
	f := &fakeGatewayProvider{id: "unit"}
	s.registry = provider.NewRegistry(f)
	ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
	defer cancel()
	call := func(dir, mode string) int {
		return gatewayRequest(ctx, s, "unit", dir, "", mode, "", false)
	}
	release, ok := s.acquireWriter(t.Context(), &detachedRun{dir: filepath.Dir(canonicalDir(a))})
	if !ok {
		t.Fatal("setup writer")
	}
	done := make(chan int, 1)
	go func() { done <- call(a, "coding") }()
	waitGatewayQueue(t, s, func() bool { return len(s.writers) == 2 })
	if call(a, "readonly") != 200 || call(b, "coding") != 200 || f.turnSeq != 2 {
		t.Fatal("independent turns blocked")
	}
	release()
	if code := <-done; code != 200 || f.turnSeq != 3 || f.lastReq.Workdir != canonicalDir(a) {
		t.Fatal("queued writer did not resume after release", code)
	}
	reserve, err := s.reserveRestore(id, canonicalDir(a))
	if err != nil {
		t.Fatal(err)
	}
	defer reserve()
	if code := call(a, "coding"); code != 409 || f.turnSeq != 3 {
		t.Fatal("gateway admitted during restore", code)
	}
}

func TestProjectGatewayRevocationStopsOwnerAndBothQueues(t *testing.T) {
	s, p, a, _, _ := newPolicyFixture(t)
	id := s.store.Create("unit", "test", a, "").ID
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	start := func(key string) <-chan int {
		done := make(chan int, 1)
		go func() {
			done <- gatewayRequest(ctx, s, "unit", a, key, "coding", "", false)
		}()
		return done
	}
	owner := start("owner")
	select {
	case <-p.started:
	case <-time.After(5 * time.Second):
		t.Fatal("provider did not start")
	}
	if release, err := s.reserveRestore(id, canonicalDir(a)); err == nil {
		release()
		t.Fatal("restore admitted during gateway turn")
	}
	writer, sameKey := start("other"), start("owner")
	waitGatewayQueue(t, s, func() bool {
		gate := s.gwLocks["owner"]
		return len(s.gwTurns) == 3 && len(s.writers) == 2 && gate != nil && gate.refs == 2
	})
	if err := s.setAccess(a, "chat"); err != nil {
		t.Fatal(err)
	}
	for _, done := range []<-chan int{owner, writer, sameKey} {
		select {
		case code := <-done:
			if code != http.StatusForbidden {
				t.Fatalf("revoked turn status %d", code)
			}
		case <-time.After(5 * time.Second):
			t.Fatal("revocation did not interrupt gateway")
		}
	}
	if len(p.started) != 0 || len(s.gwTurns) != 0 || len(s.gwLocks) != 0 || len(s.writers) != 0 {
		t.Fatal("revoked turn ran or left locks behind")
	}
	if err := s.setAccess(a, "control"); err != nil {
		t.Fatal(err)
	}
	release, err := s.reserveRestore(id, canonicalDir(a))
	if err != nil {
		t.Fatal(err)
	}
	release()
}

func TestProjectGatewayCancelledSessionWaitDoesNotUnlockOwner(t *testing.T) {
	s, _, a, _, _ := newPolicyFixture(t)
	owner, ok := s.lockGatewaySession(t.Context(), "shared")
	if !ok {
		t.Fatal("cannot lock session")
	}
	defer owner()
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	if code := gatewayRequest(ctx, s, "unit", a, "shared", "coding", "", false); code != http.StatusForbidden {
		t.Fatalf("cancelled waiter status %d", code)
	}
	if gate := s.gwLocks["shared"]; gate == nil || gate.refs != 1 || len(gate.busy) != 1 {
		t.Fatal("cancelled waiter discarded the owner's session lock")
	}
}
