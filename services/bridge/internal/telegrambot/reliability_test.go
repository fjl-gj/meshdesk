package telegrambot

import (
	"context"
	"fmt"
	"os"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/messaging"
)

func TestTelegramReceiptMultiBatchMissingSession(t *testing.T) {
	for _, mode := range []string{"at-completion", "on-retry", "revoke", "moved", "expired"} {
		t.Run(mode, func(t *testing.T) {
			h, m, c, a, b := pendingTopics(t)
			rows := slices.Clone(h.b.rows)
			h.offline.Store(true)
			if mode == "at-completion" {
				h.b.rows = rows[1:]
			}
			m.Notify(a, "run-a", "telegram", "succeeded", "answer a")
			m.Notify(b, "run-b", "telegram", "succeeded", "answer b")
			if len(m.state.Results) != 2 {
				t.Fatal("both notices should survive an interruption")
			}
			h.offline.Store(false)
			h.b.rows = rows[1:]
			n := len(h.log())
			m.retryReceipts(c)
			if len(m.state.Results) != 1 || m.state.Results[0].Message != a.Message {
				t.Fatal("missing session should wait without delaying the other topic")
			}
			m.Stop()
			m = New(m.file, "host", h.b)
			defer m.Stop()
			c = m.active.Load()
			c.api = h.c.api
			if len(m.state.Results) != 1 {
				t.Fatal("pending result not persisted")
			}
			switch mode {
			case "revoke":
				m.Revoke(func(dir string) bool { return dir != "a" })
				waitFor(t, func() bool {
					m.mu.Lock()
					defer m.mu.Unlock()
					return len(m.state.Settings.Dirs) == 1
				})
			case "moved":
				h.b.rows = slices.Clone(rows)
				h.b.rows[0].Workdir = "elsewhere"
			case "expired":
				m.state.Results[0].Expires = time.Now().Unix() - 1
			}
			m.retryReceipts(c)
			h.b.rows = rows
			m.retryReceipts(c)
			m.retryReceipts(c)
			log := h.log()[n:]
			want := 1
			if mode == "at-completion" || mode == "on-retry" {
				want = 2
			}
			if len(log) != want || len(m.state.Results) != 0 || len(h.b.jobs) != 3 ||
				log[0].Edit != b.Message || !strings.Contains(log[0].Text, "run-b") ||
				(want == 2 && (log[1].Edit != a.Message || !strings.Contains(log[1].Text, "run-a") ||
					strings.Contains(log[1].Text, "answer a"))) {
				t.Fatalf("unexpected delivery after recovery: %v", log)
			}
		})
	}
}

func TestTelegramResultRecovery(t *testing.T) {
	for _, mode := range []string{"online", "restart", "revoke", "topic_reset"} {
		t.Run(mode, func(t *testing.T) {
			h := paired(t, true)
			m, c := h.m, h.c
			th := h.open(t, 4, h.b.rows[0])
			if err := m.process(c, incoming(5, th, "private request fixture")); err != nil {
				t.Fatal(err)
			}
			j := h.b.jobs[0]
			h.offline.Store(true)
			n := len(h.log())
			m.Notify(j, "run-123", "telegram", "succeeded", "private answer fixture")
			if len(h.log()) != n || len(m.state.Results) != 1 {
				t.Fatal("terminal notice was not retained")
			}
			raw, err := os.ReadFile(m.file)
			if err != nil || strings.Contains(string(raw), "private request") || strings.Contains(string(raw), "private answer") {
				t.Fatal("text leaked to delivery metadata")
			}
			h.offline.Store(false)
			switch mode {
			case "restart":
				m.Stop()
				m = New(m.file, "host", h.b)
				defer m.Stop()
				c = m.active.Load()
				c.api = h.c.api
			case "revoke":
				m.Revoke(func(dir string) bool { return dir != "a" })
			case "topic_reset":
				st := m.Status()
				if err := m.Configure(st.Revision, st.Settings, true); err != nil {
					t.Fatal(err)
				}
			}
			var wg sync.WaitGroup
			for range 4 {
				wg.Add(1)
				go func() { defer wg.Done(); m.retryReceipts(c) }()
			}
			wg.Wait()
			m.Notify(j, "run-123", "telegram", "succeeded", "duplicate")
			log := h.log()
			m.mu.Lock()
			pending := len(m.state.Results)
			m.mu.Unlock()
			if pending != 0 || len(h.b.jobs) != 1 {
				t.Fatal("replayed task or stale outbox")
			}
			if mode == "revoke" || mode == "topic_reset" {
				if len(log) != n {
					t.Fatal("delivered to a stale destination")
				}
				return
			}
			if len(log) != n+1 || log[n].Edit != j.Message || len(log[n].Markup.Rows) == 0 || !strings.Contains(log[n].Text, "Completed") {
				t.Fatalf("recovery did not edit the original bot message exactly once: %v", log[n:])
			}
			if strings.Contains(log[n].Text, "private answer") != (mode == "online") {
				t.Fatal("unexpected answer recovery")
			}
		})
	}
}

type stopBackend struct {
	*backend
	calls []string
}

func (b *stopBackend) StopTelegram(job *Job, runID string, queue bool) bool {
	b.calls = append(b.calls, fmt.Sprintf("%s:%s:%d:%t:%t", job.Target.ID, runID, job.Thread, job.Grant.CanChat(), queue))
	return true
}

func TestTelegramControlsAndFailedCreate(t *testing.T) {
	h := paired(t, false)
	m, c := h.m, h.c
	b := &stopBackend{backend: h.b}
	m.mu.Lock()
	m.backend = b
	b.rows[0].Running, b.rows[0].RunID = true, "run"
	m.mu.Unlock()
	h.open(t, 4, b.rows[0])
	for i, cmd := range []string{"/stop", "停止", "取消任务", "清空队列", "停止全部", "停止2", "查进度", "切换2", "would fall through"} {
		if err := m.process(c, incoming(int64(i+5), 0, cmd)); err != nil {
			t.Fatal(err)
		}
	}
	if len(b.jobs) != 0 || strings.Join(b.calls, ",") != "a:run:0:true:false,a:run:0:true:false,a:run:0:true:false,a:run:0:true:true" {
		t.Fatalf("control reached wrong path %+v", b.calls)
	}
	h.open(t, 15, b.rows[0])
	_ = m.process(c, incoming(16, 0, "发送 停止"))
	key := h.button(t, 0, action{kind: "create", arg: "removed", target: Target{Dir: "b"}})
	_ = m.process(c, pressed(17, 0, key))
	_ = m.process(c, incoming(18, 0, "unsafe fallback"))
	if len(b.jobs) != 1 || b.jobs[0].Target.ID != "a" || b.creates != 0 {
		t.Fatal("failed creation fell back to previous selection")
	}
}

func TestTelegramUniqueLabelsAcrossPages(t *testing.T) {
	h := paired(t, false)
	m := h.m
	m.mu.Lock()
	defer m.mu.Unlock()
	h.b.rows = nil
	for i := range 252 {
		h.b.rows = append(h.b.rows, messaging.Session{ID: fmt.Sprintf("codex_identical_prefix_%04d", i), ProviderID: "codex", Workdir: "a", Title: strings.Repeat("同名", 60), Access: "chat", UpdatedAt: time.Now()})
	}
	first := map[Target]string{}
	for pass := range 2 {
		for page := range 42 {
			m.list(h.c, 0, action{kind: "list", page: page})
			log := h.log()
			seen := map[string]bool{}
			for _, row := range log[len(log)-1].Markup.Rows[:6] {
				v := row[0]
				if seen[v.Text] {
					t.Fatalf("duplicate visible label %q", v.Text)
				}
				seen[v.Text] = true
				to := m.actions[v.Data].target
				if pass == 0 {
					first[to] = v.Text
				}
				if first[to] != v.Text || !strings.Contains(v.Text, m.tag(to)) {
					t.Fatal("unstable tag after reorder")
				}
			}
		}
		slices.Reverse(h.b.rows)
	}
	if len(first) != 252 {
		t.Fatal("pagination lost sessions")
	}
}

func TestTelegramTopicSidebarAndFallback(t *testing.T) {
	h := paired(t, true)
	m := h.m
	h.noSidebar.Store(true)
	if err := m.Test(context.Background()); err != nil {
		t.Fatal(err)
	}
	st := m.Status()
	if !st.Settings.Topics || st.TopicSidebar || st.TopicError != "sidebar" {
		t.Fatalf("sidebar state %q", st.TopicError)
	}
	h.ignoreEnable.Store(true)
	if err := m.Configure(st.Revision, st.Settings, false); err != nil {
		t.Fatal(err)
	}
	st = m.Status()
	if !st.Settings.Topics || st.TopicSidebar || st.TopicError != "sidebar" {
		t.Fatal("read-back missing")
	}
	h.ignoreEnable.Store(false)
	if err := m.Configure(st.Revision, st.Settings, false); err != nil {
		t.Fatal(err)
	}
	st = m.Status()
	if !st.TopicSidebar || st.TopicError != "" || h.settingsWrites.Load() != 2 {
		t.Fatal("sidebar retry failed")
	}
}

type aliasBackend struct{ *backend }

type originBackend struct{ *backend }

func (b *originBackend) CreateSessionWithOrigin(p, dir, title, origin string) (messaging.Session, error) {
	s, err := b.CreateSession(p, dir, title)
	s.OriginForm = origin
	b.rows[len(b.rows)-1] = s
	return s, err
}

func TestTelegramTopicPinsOriginAndNewSession(t *testing.T) {
	h := paired(t, true)
	m := h.m
	m.mu.Lock()
	m.backend = &originBackend{h.b}
	h.b.rows[0].OriginForm = "cli"
	m.state.Threads[99] = Target{ID: "a", Provider: "agent", Dir: "a"}
	m.mu.Unlock()
	th := h.open(t, 4, h.b.rows[0])
	if th != 99 || m.state.Threads[th].OriginForm != "cli" {
		t.Fatal("legacy topic lost canonical origin")
	}
	key := h.button(t, th, action{kind: "create", arg: "agent", target: Target{Dir: "a", Provider: "agent", OriginForm: "desktop"}})
	_ = m.process(h.c, pressed(5, th, key))
	last := h.b.rows[len(h.b.rows)-1]
	other := m.threadOf(target(last))
	if last.OriginForm != "desktop" || other == 0 || other == th {
		t.Fatal("new topic did not retain independent source")
	}
	h.b.rows[0].OriginForm = "desktop"
	_ = m.process(h.c, incoming(6, th, "stale source"))
	_ = m.process(h.c, incoming(7, other, "valid"))
	if len(h.b.jobs) != 1 || h.b.jobs[0].Thread != other || h.b.jobs[0].Target.OriginForm != "desktop" {
		t.Fatal("topic crossed origin")
	}
	j := h.b.jobs[0]
	if !m.TopicCurrent(j) {
		t.Fatal("valid topic rejected")
	}
	closed := incoming(8, other, "")
	closed.Message.Closed = []byte("{}")
	if err := m.process(h.c, closed); err != nil {
		t.Fatal(err)
	}
	if m.TopicCurrent(j) || m.state.Threads[th].ID == "" {
		t.Fatal("closed topic stayed executable or affected another topic")
	}
}

func (b *aliasBackend) ResolveSession(id string) (messaging.Session, bool) {
	if id == "native" {
		id = "a"
	}
	return b.backend.ResolveSession(id)
}

func TestTelegramAliasKeepsTopicAndWorkspace(t *testing.T) {
	h := paired(t, true)
	m := h.m
	m.mu.Lock()
	m.backend = &aliasBackend{h.b}
	m.state.Threads[99] = Target{ID: "native", Provider: "agent", Dir: "a"}
	m.mu.Unlock()
	if th := h.open(t, 4, h.b.rows[0]); th != 99 {
		t.Fatal("canonical target did not reuse existing topic")
	}
	_ = m.process(h.c, incoming(5, 99, "continued"))
	h.b.rows[0].Workdir = "b"
	_ = m.process(h.c, incoming(6, 99, "wrong project"))
	if len(h.b.jobs) != 1 || h.b.jobs[0].Thread != 99 || h.b.jobs[0].Target.Dir != "a" {
		t.Fatal("alias crossed workspace")
	}
}

func TestTelegramFailedTopicSwitchPausesOnlyThatInput(t *testing.T) {
	h := paired(t, true)
	a, b := h.open(t, 4, h.b.rows[0]), h.open(t, 5, h.b.rows[1])
	key := h.button(t, a, action{kind: "create", arg: "removed", target: Target{Dir: "b"}})
	_ = h.m.process(h.c, pressed(6, a, key))
	_ = h.m.process(h.c, incoming(7, a, "failed switch"))
	_ = h.m.process(h.c, incoming(8, b, "still active"))
	if len(h.b.jobs) != 1 || h.b.jobs[0].Thread != b {
		t.Fatal("failed switch crossed topic")
	}
	if h.open(t, 9, h.b.rows[0]) != a {
		t.Fatal("lost topic mapping")
	}
	_ = h.m.process(h.c, incoming(10, a, "resumed"))
	if len(h.b.jobs) != 2 || h.b.jobs[1].Thread != a {
		t.Fatal("could not resume after explicit selection")
	}
}
