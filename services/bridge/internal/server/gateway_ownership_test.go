package server

import (
	"database/sql"
	"encoding/json"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/store"
)

func TestProjectGatewayIndexParity(t *testing.T) {
	for _, tc := range []string{
		"same-project", "known-conflict", "workspace-changed-while-waiting",
		"index-only-conflict", "index-only-matching", "unindexed", "invalid-index", "excluded",
	} {
		t.Run(tc, func(t *testing.T) {
			root := t.TempDir()
			provider.SetProviderPrefsPath(filepath.Join(root, "prefs.json"))
			t.Cleanup(func() { provider.SetProviderPrefsPath("") })
			a, b := canonicalDir(t.TempDir()), canonicalDir(t.TempDir())
			st, err := store.NewSessionStore(filepath.Join(root, "sessions.json"))
			if err != nil {
				t.Fatal(err)
			}
			f := &gatewayAGY{fakeGatewayProvider{id: "antigravity"}}
			s := New("test", []string{a}, "test", nil, provider.NewRegistry(f), st)
			s.brainDir = filepath.Join(root, "antigravity", "brain")
			seedNativeRoot(t, root, "antigravity", a)
			rec, err := st.CreateSession("antigravity", "demo", a, "", store.SessionOptions{OriginForm: "desktop"})
			if err != nil {
				t.Fatal(err)
			}
			if err = st.SetRemoteSessionID(rec.ID, "demo"); err != nil {
				t.Fatal(err)
			}
			s.gwSessions["same"] = gatewaySessionEntry{ProviderID: "antigravity", OriginForm: "desktop", RemoteSessionID: "demo", Workdir: a}
			db, err := sql.Open("sqlite", filepath.Join(root, "antigravity", "conversation_summaries.db"))
			if err != nil {
				t.Fatal(err)
			}
			defer db.Close()
			move := func() {
				uri, _ := json.Marshal([]string{(&url.URL{Scheme: "file", Path: "/" + strings.TrimPrefix(filepath.ToSlash(b), "/")}).String()})
				if _, err := db.Exec("UPDATE conversation_summaries SET workspace_uris=?", string(uri)); err != nil {
					t.Fatal(err)
				}
			}
			if strings.HasPrefix(tc, "index-only-") {
				p := filepath.Join(s.brainDir, "demo", ".system_generated", "logs", "transcript.jsonl")
				if err := os.Rename(p, p+".pending"); err != nil {
					t.Fatal(err)
				}
			}
			if strings.HasSuffix(tc, "-conflict") {
				move()
			}
			switch tc {
			case "unindexed":
				_, err = db.Exec("DELETE FROM conversation_summaries")
			case "invalid-index":
				_, err = db.Exec("UPDATE conversation_summaries SET workspace_uris='not-json'")
			case "excluded":
				_, err = db.Exec("UPDATE conversation_summaries SET killed=1")
			}
			if err != nil {
				t.Fatal(err)
			}
			release, ok := s.acquireWriter(t.Context(), &detachedRun{dir: a})
			if !ok {
				t.Fatal("writer")
			}
			d, ok := s.loadAnySession(rec.ID)
			if !ok {
				t.Fatal("no fixture")
			}
			r, _, _ := s.dispatchOrEnqueueTurn(rec.ID, d, f, a, "hello", "", "", "desktop")
			if r != nil {
				waitGatewayQueue(t, s, func() bool { return len(s.writers) == 2 })
			}
			if tc == "workspace-changed-while-waiting" {
				if r == nil {
					t.Fatal("expected writer to reach the waiting state")
				}
				// A second channel may already have submitted the next turn.
				// Once the project changes it must not auto-advance.
				if _, queued, _ := s.dispatchOrEnqueueTurn(rec.ID, d, f, a, "next", "", "", "mobile"); !queued {
					t.Fatal("expected a waiting mobile turn")
				}
				move()
			}
			release()
			waitRunEnd(t, s, rec.ID)
			if tc == "workspace-changed-while-waiting" && (len(s.listQueue(rec.ID)) != 0 || len(s.interrupted[rec.ID]) != 1) {
				t.Fatal("project changed but the next turn was not paused")
			}
			desktop := f.turnSeq
			c := gatewayRequest(t.Context(), s, "antigravity", a, "same", "readonly", "", false)
			t.Logf("Bridge provider calls=%d, gateway HTTP %d", desktop, c)
			if tc == "same-project" || tc == "index-only-matching" || tc == "unindexed" {
				if desktop != 1 || c != 200 {
					t.Fatal("same project rejected")
				}
			} else if desktop != 0 || c != 409 {
				t.Errorf("expected conflict rejection for both entry points")
			}
		})
	}
}

func TestProjectGatewayMirror(t *testing.T) {
	for _, shared := range []bool{false, true} {
		t.Run(map[bool]string{true: "same-file", false: "independent-files"}[shared], func(t *testing.T) {
			root, a := t.TempDir(), canonicalDir(t.TempDir())
			provider.SetProviderPrefsPath(filepath.Join(root, "prefs.json"))
			t.Cleanup(func() { provider.SetProviderPrefsPath("") })
			f := &gatewayAGY{fakeGatewayProvider{id: "antigravity"}}
			s := New("test", []string{a}, "test", nil, provider.NewRegistry(f), nil)
			s.brainDir = filepath.Join(root, "antigravity", "brain")
			path := func(runtime string) string {
				return filepath.Join(root, runtime, "brain", "demo", ".system_generated", "logs", "transcript.jsonl")
			}
			seedNativeRoot(t, root, "antigravity", a)
			seedNativeRoot(t, root, "antigravity-cli", a)
			if shared {
				cli := path("antigravity-cli")
				if err := os.Rename(cli, cli+".original"); err != nil {
					t.Fatal(err)
				}
				if err := os.Link(path("antigravity"), cli); err != nil {
					t.Skip(err)
				}
			}
			cli, ok := s.loadAnySession("agy_~cli~demo")
			if !ok {
				t.Fatal("missing CLI")
			}
			desk, ok := s.loadAnySession("agy_~desktop~demo")
			if !ok || (cli.ID == desk.ID) != shared {
				t.Fatal("fixture canonical IDs")
			}
			s.gwSessions["existing"] = gatewaySessionEntry{ProviderID: "antigravity", OriginForm: "cli", RemoteSessionID: "demo", Workdir: a}
			r := newDetachedRun(desk.ID, runAlias(desk.ProviderID, a, "demo", desk.OriginForm), "hello", func() {})
			r.dir, r.provider, r.origin, r.nativeID = a, desk.ProviderID, desk.OriginForm, "demo"
			if ok, _ := s.tryRegisterRunOrEnqueue(r, nil); !ok {
				t.Fatal("reservation")
			}
			c := gatewayRequest(t.Context(), s, "antigravity", a, "existing", "readonly", "", false)
			s.unregisterRun(r)
			t.Logf("cli=%s desktop=%s status=%d providerCalls=%d", cli.ID, desk.ID, c, f.turnSeq)
			if shared && (c != 409 || f.turnSeq != 0) {
				t.Error("gateway admitted alias for same physical transcript while desktop run active")
			}
			if !shared && c != 200 {
				t.Error("independent CLI blocked")
			}
			// Reverse direction. A live gateway reservation must reject a
			// mirrored studio turn, not attach it to the gateway's queue.
			gw, _, err := s.registerGatewayTurn(a, "readonly", func() {})
			if err != nil {
				t.Fatal(err)
			}
			if err := s.claimGatewayNative(gw, "antigravity", "cli", "demo"); err != nil {
				t.Fatal(err)
			}
			started, queued := s.tryRegisterRunOrEnqueue(r, &QueuedTurn{Prompt: "pending"})
			if started == shared || len(queued) != 0 {
				t.Fatalf("unexpected reverse admission or queue: started=%t queued=%d", started, len(queued))
			}
			if started {
				s.unregisterRun(r)
			}
			s.mu.Lock()
			delete(s.gwTurns, gw)
			s.mu.Unlock()
			if ok, _ := s.tryRegisterRunOrEnqueue(r, nil); !ok {
				t.Fatal("mirror remained busy after release")
			}
			s.unregisterRun(r)
			// A pending prompt retains its place between unregister and
			// queue advance, including through the other physical name.
			s.enqueueTurn(desk.ID, QueuedTurn{provider: "antigravity", dir: a, nativeID: "demo", origin: "desktop"})
			err = s.claimGatewayNative(&detachedRun{dir: a}, "antigravity", "cli", "demo")
			if (err != nil) != shared {
				t.Fatalf("unexpected queue conflict: %v", err)
			}
		})
	}
}
