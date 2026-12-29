package server

import (
	"context"
	"database/sql"
	"encoding/json"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/store"
)

func linkGatewayTranscripts(t *testing.T, root string) {
	t.Helper()
	path := func(app string) string {
		return filepath.Join(root, app, "brain", "demo", ".system_generated", "logs", "transcript.jsonl")
	}
	p := path("antigravity")
	if err := os.Rename(p, p+".old"); err != nil {
		t.Fatal(err)
	}
	if err := os.Link(path("antigravity-cli"), p); err != nil {
		t.Skip(err)
	}
}

func moveGatewayWorkspace(t *testing.T, root, app string, dirs ...string) {
	t.Helper()
	db, e := sql.Open("sqlite", filepath.Join(root, app, "conversation_summaries.db"))
	if e != nil {
		t.Fatal(e)
	}
	defer db.Close()
	var us []string
	for _, d := range dirs {
		us = append(us, (&url.URL{Scheme: "file", Path: "/" + strings.TrimPrefix(filepath.ToSlash(d), "/")}).String())
	}
	b, _ := json.Marshal(us)
	if _, e = db.Exec("UPDATE conversation_summaries SET workspace_uris=?", string(b)); e != nil {
		t.Fatal(e)
	}
}

func TestProjectGatewayWorkspaceChanges(t *testing.T) {
	for _, mode := range []string{"single", "other-first", "other-second", "repeat-same", "move-both-live", "move-one-live", "same-live", "distinct-live"} {
		t.Run(mode, func(t *testing.T) {
			root := t.TempDir()
			a, b := canonicalDir(t.TempDir()), canonicalDir(t.TempDir())
			provider.SetProviderPrefsPath(filepath.Join(root, "prefs.json"))
			t.Cleanup(func() { provider.SetProviderPrefsPath("") })
			st, e := store.NewSessionStore(filepath.Join(root, "sessions.json"))
			if e != nil {
				t.Fatal(e)
			}
			f := &gatewayAGY{fakeGatewayProvider{id: "antigravity"}}
			allowed := []string{a}
			live := strings.HasSuffix(mode, "-live")
			if live {
				allowed = append(allowed, b)
			}
			s := New("host", allowed, "test", nil, provider.NewRegistry(f), st)
			s.brainDir = filepath.Join(root, "antigravity", "brain")
			seedNativeRoot(t, root, "antigravity", a)
			target, origin := a, "desktop"
			var wantOK bool
			if live {
				seedNativeRoot(t, root, "antigravity-cli", a)
				if mode != "distinct-live" {
					linkGatewayTranscripts(t, root)
				}
				origin = "cli"
				r := newDetachedRun("agy_~desktop~demo", runAlias("antigravity", a, "demo", "desktop"), "first", func() {})
				r.dir, r.provider, r.origin, r.nativeID = a, "antigravity", "desktop", "demo"
				if ok, _ := s.tryRegisterRunOrEnqueue(r, nil); !ok {
					t.Fatal("failed reservation")
				}
				defer s.unregisterRun(r)
				if strings.HasPrefix(mode, "move-") {
					target = b
					moveGatewayWorkspace(t, root, "antigravity-cli", b)
					if mode == "move-both-live" {
						moveGatewayWorkspace(t, root, "antigravity", b)
					}
				}
				wantOK = mode == "distinct-live"
			} else {
				rec, e := st.CreateSession("antigravity", "demo", a, "", store.SessionOptions{OriginForm: "desktop"})
				if e != nil {
					t.Fatal(e)
				}
				if e := st.SetRemoteSessionID(rec.ID, "demo"); e != nil {
					t.Fatal(e)
				}
				switch mode {
				case "other-first":
					moveGatewayWorkspace(t, root, "antigravity", b, a)
				case "other-second":
					moveGatewayWorkspace(t, root, "antigravity", a, b)
				case "repeat-same":
					moveGatewayWorkspace(t, root, "antigravity", a, a)
				}
				d, ok := s.loadAnySession(rec.ID)
				if !ok {
					t.Fatal("fixture")
				}
				s.dispatchOrEnqueueTurn(rec.ID, d, f, a, "hello", "", "", "desktop")
				waitRunEnd(t, s, rec.ID)
				wantOK = mode == "single" || mode == "repeat-same"
				if (f.turnSeq > 0) != wantOK {
					t.Error("Bridge inconsistent workspace")
				}
			}
			s.gwSessions["bound"] = gatewaySessionEntry{ProviderID: "antigravity", OriginForm: origin, RemoteSessionID: "demo", Workdir: target}
			before := f.turnSeq
			code := gatewayRequest(t.Context(), s, "antigravity", target, "bound", "readonly", "", false)
			t.Logf("gateway status=%d calls=%d", code, f.turnSeq-before)
			if wantOK && (code != 200 || f.turnSeq != before+1) || !wantOK && (code != 409 || f.turnSeq != before) {
				t.Errorf("unexpected gateway admission, wantOK=%v", wantOK)
			}
		})
	}
}

func TestProjectGatewayMirrorReadPolicy(t *testing.T) {
	for _, mode := range []string{"independent", "mirror-conflict", "mirror-same"} {
		t.Run(mode, func(t *testing.T) {
			s, _, a, b, _ := newPolicyFixture(t)
			root := t.TempDir()
			s.brainDir = filepath.Join(root, "antigravity", "brain")
			seedNativeRoot(t, root, "antigravity", a)
			cli := b
			if mode == "mirror-same" {
				cli = a
			}
			seedNativeRoot(t, root, "antigravity-cli", cli)
			if mode != "independent" {
				linkGatewayTranscripts(t, root)
			}
			if e := s.setAccess(b, "hidden"); e != nil {
				t.Fatal(e)
			}
			id := "agy_~desktop~demo"
			d, ok := s.loadAnySession(id)
			if !ok {
				t.Fatal("fixture")
			}
			pc := policyRequest(s, false, "GET", id+"?resolveOnly=1")
			phone := policyRequest(s, true, "GET", id+"?resolveOnly=1")
			cliResp := policyRequest(s, true, "GET", "agy_~cli~demo?resolveOnly=1")
			bot := &chatBackend{s}
			ref, ok := bot.ResolveSession(id)
			if mode == "mirror-conflict" {
				if phone.Code != 403 || pc.Code != 403 || cliResp.Code != 403 || s.matchesTurnTarget(d) ||
					len(d.Messages) != 0 || d.Title != "" || len(d.Artifacts) != 0 {
					t.Fatalf("unexpected read: mobile=%d PC=%d CLI=%d detail=%+v", phone.Code, pc.Code, cliResp.Code, d)
				}
				if ok && (ref.CanChat || ref.Workdir != "" || ref.Title == "antigravity-cli") {
					t.Fatal("conflicting target available to messaging")
				}
				if _, err := bot.History(ref, 1, false); err == nil {
					t.Fatal("conflicting history available to messaging")
				}
				if len(bot.ListSessions()) != 0 {
					t.Fatal("conflicting mirror surfaced in list")
				}
				return
			}
			if !ok || phone.Code != 200 || pc.Code != 200 || !s.matchesTurnTarget(d) {
				t.Fatal("valid read denied")
			}
			h, err := bot.History(ref, 1, false)
			if err != nil {
				t.Fatal(err)
			}
			reply := nativeAPI(t, s, "GET", id+"?resolveOnly=1", nil)
			mobile, _ := json.Marshal(reply["session"].(map[string]any)["messages"])
			for _, data := range []string{h, pc.Body.String(), string(mobile)} {
				if !strings.Contains(data, "antigravity") || strings.Contains(data, "antigravity-cli") != (mode == "mirror-same") {
					t.Fatalf("wrong history: %s", data)
				}
			}
			if (cliResp.Code == 200) != (mode == "mirror-same") {
				t.Fatalf("CLI access = %d", cliResp.Code)
			}
		})
	}
}

func TestProjectGatewayWarmMirrorPolicy(t *testing.T) {
	s, _, a, b, _ := newPolicyFixture(t)
	root := t.TempDir()
	s.brainDir = filepath.Join(root, "antigravity", "brain")
	seedNativeRoot(t, root, "antigravity", a)
	seedNativeRoot(t, root, "antigravity-cli", a)
	linkGatewayTranscripts(t, root)
	id := "agy_~desktop~demo"
	run := newDetachedRun(id, runAlias("antigravity", a, "demo", "desktop"), "first", func() {})
	run.dir, run.provider, run.origin, run.nativeID = a, "antigravity", "desktop", "demo"
	s.registerRun(run)
	defer s.unregisterRun(run)
	allowed, closeReader := s.streamAccess(run)
	defer closeReader()
	if !allowed() || len(s.visibleSessions(s.listMergedSessions())) != 1 {
		t.Fatal("valid mirror unavailable")
	}
	epoch := s.policyEpoch
	moveGatewayWorkspace(t, root, "antigravity-cli", b)
	if allowed() || s.sessionLevel(id) >= view || s.policyEpoch != epoch {
		t.Fatal("live stream survived conflicting index update without policy change")
	}
	if rows := s.listMergedSessions(); len(rows) != 0 {
		t.Fatalf("stale catalog exposed conflicting data: %+v", rows)
	}
	if len(s.sessionsCache) != 1 || s.sessionsCache[0].Workdir != canonicalDir(a) {
		t.Fatal("filter mutated shared cache")
	}
	moveGatewayWorkspace(t, root, "antigravity", b)
	for _, origin := range []string{"cli", "desktop"} {
		second := newDetachedRun("agy_~"+origin+"~demo", runAlias("antigravity", b, "demo", origin), "second", func() {})
		second.dir, second.provider, second.origin, second.nativeID = b, "antigravity", origin, "demo"
		if started, queued := s.tryRegisterRunOrEnqueue(second, &QueuedTurn{Prompt: "second"}); started || len(queued) > 0 {
			t.Fatal("a moving index allowed a second writer or cross-project queue")
		}
	}
}

func TestProjectGatewayEmptyProjectRedactsCatalog(t *testing.T) {
	s, _, a, b, _ := newPolicyFixture(t)
	root := t.TempDir()
	s.brainDir = filepath.Join(root, "antigravity", "brain")
	seedNativeRoot(t, root, "antigravity", a)
	moveGatewayWorkspace(t, root, "antigravity", a, b)
	if rows := s.listMergedSessions(); len(rows) != 0 {
		t.Fatalf("conflicting summary exposed: %+v", rows)
	}
	d, ok := s.loadAnySession("agy_~desktop~demo")
	if !ok || d.Workdir != "" || d.Title != "" || len(d.Messages) > 0 || len(d.Artifacts) > 0 {
		t.Fatalf("ambiguous workspace detail not redacted: %+v", d)
	}
}

type gatewayMovingProject struct {
	gatewayAGY
	move func()
}

func (g *gatewayMovingProject) RunTurn(_ context.Context, req provider.TurnRequest, emit func(provider.StreamEvent)) (provider.TurnResult, error) {
	emit(provider.StreamEvent{Type: "delta", Text: "before"})
	g.move()
	emit(provider.StreamEvent{Type: "delta", Text: "after-move"})
	return provider.TurnResult{AssistantText: "after-move", RemoteSessionID: req.RemoteSessionID}, nil
}

func TestProjectGatewayMovingStream(t *testing.T) {
	for _, mode := range []string{"stream", "response"} {
		t.Run(mode, func(t *testing.T) {
			s, _, a, b, _ := newPolicyFixture(t)
			root := t.TempDir()
			s.brainDir = filepath.Join(root, "antigravity", "brain")
			seedNativeRoot(t, root, "antigravity", a)
			prov := &gatewayMovingProject{move: func() { moveGatewayWorkspace(t, root, "antigravity", b) }}
			ctx, cancel := context.WithCancel(t.Context())
			defer cancel()
			req := httptest.NewRequestWithContext(ctx, "POST", "/", nil)
			w := httptest.NewRecorder()
			run := &detachedRun{provider: "antigravity", origin: "desktop", nativeID: "demo", dir: a, cancel: cancel}
			s.executeGatewayTurn(w, req, run, prov, "antigravity", "", func(string) {}, mode == "stream", provider.TurnRequest{RemoteSessionID: "demo", Workdir: a, OriginForm: "desktop"})
			if strings.Contains(w.Body.String(), "after-move") || (mode == "response" && w.Code != 403) ||
				(mode == "stream" && (!strings.Contains(w.Body.String(), "before") || ctx.Err() == nil)) {
				t.Fatalf("incorrect response after project change: %d %s", w.Code, w.Body.String())
			}
		})
	}
}
