package server

import (
	"context"
	"encoding/json"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/discovery"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/messaging"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestProjectBridgeNativeIdentity(t *testing.T) {
	s, _, a, _, _ := newPolicyFixture(t)
	a = canonicalDir(a)
	original := s.store.Create("codex", "bridge name", a, "").ID
	if err := s.store.AppendMessage(original, "user", "old-user", ""); err != nil {
		t.Fatal(err)
	}
	if err := s.store.AppendMessage(original, "assistant", "old-answer", "demo"); err != nil {
		t.Fatal(err)
	}
	if err := s.store.SetRemoteSessionID(original, "demo"); err != nil {
		t.Fatal(err)
	}
	if s.SetSessionPermissionMode(original, "auto_edits") != "auto_edits" {
		t.Fatal("mode error")
	}
	oldRows := s.listMergedSessions()
	dir := filepath.Join(t.TempDir(), "sessions")
	if err := os.Mkdir(dir, 0700); err != nil {
		t.Fatal(err)
	}
	wd, _ := json.Marshal(a)
	frames := []string{
		`{"type":"session_meta","payload":{"id":"demo","cwd":` + string(wd) + `,"source":"vscode"}}`,
		`{"type":"response_item","payload":{"type":"message","role":"user","content":[{"text":"old-user"}]}}`,
		`{"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"text":"old-answer"}]}}`,
		`{"type":"response_item","payload":{"type":"message","role":"user","content":[{"text":"new-user"}]}}`,
		`{"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"text":"new-answer"}]}}`,
	}
	if err := os.WriteFile(filepath.Join(dir, "rollout-demo.jsonl"), []byte(strings.Join(frames, "\n")), 0600); err != nil {
		t.Fatal(err)
	}
	s.codexIdx = discovery.NewCodexIndex(dir)
	s.invalidateSessionsCache()
	rows := s.listMergedSessions()
	if len(rows) != 1 || rows[0].ID != original {
		t.Fatal("bad fixture", len(rows))
	}
	b := &chatBackend{s}
	last := func(id string) string {
		v, err := b.History(messaging.Session{ID: id, ProviderID: "codex", Workdir: a}, 3, true)
		if err != nil {
			t.Fatal(err)
		}
		return v
	}
	if len(oldRows) != 1 || oldRows[0].ID != rows[0].ID || last(original) != "new-answer" || last("cdx_demo") != "new-answer" || s.GetSessionPermissionMode("cdx_demo") != "auto_edits" {
		t.Fatal("native alias split from history or mode")
	}
	other := s.store.Create("codex", "other", t.TempDir(), "").ID
	if err := s.store.SetRemoteSessionID(other, "demo"); err != nil {
		t.Fatal(err)
	}
	foreign, _ := s.loadAnySession(other)
	if foreign.ID == original || s.matchesTurnTarget(foreign) || len(foreign.Messages) > 0 {
		t.Fatal("same native id crossed project boundary")
	}
	_, cancel := context.WithCancel(context.Background())
	defer cancel()
	alias := runAlias("codex", a, "demo")
	run := newDetachedRun(original, alias, "first", cancel)
	run.provider = "codex"
	run.dir = a
	s.tryRegisterRunOrEnqueue(run, &QueuedTurn{Prompt: "first", provider: "codex", dir: a})
	next := newDetachedRun("cdx_demo", alias, "next", cancel)
	next.provider = "codex"
	next.dir = a
	registered, snap := s.tryRegisterRunOrEnqueue(next, &QueuedTurn{Prompt: "next", provider: "codex", dir: a})
	if registered || len(snap) != 1 || len(s.listQueue("cdx_demo")) != 1 || len(s.listQueue(original)) != 1 {
		t.Fatal("queues diverged")
	}
	d, _ := s.loadAnySession("cdx_demo")
	if d.ID != original || !s.taskState(taskActor{local: true}, control, d)["canCancel"].(bool) {
		t.Fatal("cannot control via alias")
	}
}
