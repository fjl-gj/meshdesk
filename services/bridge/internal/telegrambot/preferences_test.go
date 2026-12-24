package telegrambot

import (
	"context"
	"os"
	"strings"
	"sync"
	"testing"
)

func TestTelegramAutomaticTopicsAndAccount(t *testing.T) {
	for _, tc := range []struct {
		name                          string
		request, reject, ignore, want bool
		writes                        int32
	}{
		{"confirmed", true, false, false, true, 1},
		{"older_api", true, true, false, false, 1},
		{"unverified_success", true, false, true, false, 1},
		{"opt_out", false, false, false, false, 0},
	} {
		t.Run(tc.name, func(t *testing.T) {
			h := newHarness(t)
			h.rejectEnable.Store(tc.reject)
			h.ignoreEnable.Store(tc.ignore)
			m := h.m
			if err := m.SetStudioLanguage("en"); err != nil {
				t.Fatal(err)
			}
			if err := m.Begin(context.Background(), "55555:"+strings.Repeat("sample", 6), "", Settings{Level: "chat", Dirs: []string{"a"}, Topics: tc.request}); err != nil {
				t.Fatal(err)
			}
			h.c = m.active.Load()
			_, code, _ := strings.Cut(m.Status().Link, "?start=")
			u := incoming(1, 0, "/start "+code)
			u.Message.From = user{ID: 12345, FirstName: "  小\n明\u202e", LastName: "李"}
			if err := m.process(h.c, u); err != nil {
				t.Fatal(err)
			}
			pending := m.Status()
			if pending.Account != "小 明 李 · ID 12345" || !strings.Contains(h.log()[0].Text, "Confirm") {
				t.Fatalf("wrong pending name or language: %q", pending.Account)
			}
			if m.Confirm("invalid") == nil || h.settingsWrites.Load() != 0 {
				t.Fatal("remote change before user confirmation")
			}
			if err := m.SetStudioLanguage("zh"); err != nil {
				t.Fatal(err)
			}
			if err := m.Confirm(pending.Candidate); err != nil {
				t.Fatal(err)
			}
			waitFor(t, func() bool { return len(h.log()) >= 2 })
			st := m.Status()
			if st.Account != "小 明 李 · ID …2345" || st.State != "connected" || st.Error != "" || st.Settings.Language != "auto" ||
				st.Settings.Topics != tc.want || st.TopicSupport != tc.want || st.TopicFallback != (tc.request && !tc.want) || h.settingsWrites.Load() != tc.writes {
				t.Fatalf("unexpected connection %s %q topics=%t fallback=%t writes=%d", st.State, st.Account, st.Settings.Topics, st.TopicFallback, h.settingsWrites.Load())
			}
			if !strings.Contains(h.log()[1].Text, "搜索") {
				t.Fatal("home did not use latest Studio language")
			}
			if got := h.open(t, 2, h.b.rows[0]); (got > 0) != tc.want {
				t.Fatal("incorrect chat destination")
			}
			if h.settingsWrites.Load() != tc.writes {
				t.Fatal("session selection changed bot settings")
			}
		})
	}
}

func TestTelegramExistingBindingAndTopicRetry(t *testing.T) {
	h := paired(t, false)
	m := h.m
	h.open(t, 4, h.b.rows[0])
	grant := m.Capture("a")
	h.topics.Store(false)
	h.rejectEnable.Store(true)
	st := m.Status()
	cfg := st.Settings
	cfg.Topics = true
	if m.Configure("stale", cfg, false) == nil || h.settingsWrites.Load() != 0 {
		t.Fatal("stale action made a remote change")
	}
	if err := m.Configure(st.Revision, cfg, false); err != nil {
		t.Fatal(err)
	}
	st = m.Status()
	if !st.TopicFallback || st.Settings.Topics || m.Capture("a") != grant || h.settingsWrites.Load() != 1 {
		t.Fatal("failed enable interrupted private chat")
	}
	if err := m.process(h.c, incoming(5, 0, "still selected")); err != nil || len(h.b.jobs) != 1 {
		t.Fatal("lost private target")
	}
	h.rejectEnable.Store(false)
	var wg sync.WaitGroup
	results := make(chan error, 2)
	for range 2 {
		wg.Add(1)
		go func() { defer wg.Done(); results <- m.Configure(st.Revision, cfg, false) }()
	}
	wg.Wait()
	if (<-results == nil) == (<-results == nil) {
		t.Fatal("expected exactly one accepted transition")
	}
	st = m.Status()
	if st.TopicFallback || !st.Settings.Topics || grant.Context.Err() == nil || h.settingsWrites.Load() != 2 {
		t.Fatal("failed to commit a single verified transition")
	}
	_ = m.process(h.c, incoming(6, 0, "must not reach the old target"))
	if len(h.b.jobs) != 1 {
		t.Fatal("private selection crossed into topic mode")
	}
	th := h.open(t, 7, h.b.rows[0])
	if th == 0 {
		t.Fatal("no independent topic after retry")
	}
	cfg.Topics = false
	if err := m.Configure(st.Revision, cfg, false); err != nil || !h.topics.Load() || h.settingsWrites.Load() != 2 {
		t.Fatal("local opt-out changed remote settings")
	}
	_ = m.process(h.c, incoming(8, th, "outside private mode"))
	if len(h.b.jobs) != 1 {
		t.Fatal("inactive topic delivered to private chat")
	}
}

func TestTelegramExternalTopicChange(t *testing.T) {
	h := paired(t, true)
	m := h.m
	th := h.open(t, 4, h.b.rows[0])
	grant := m.Capture("a")
	st := m.Status()
	h.topics.Store(false)
	if err := m.Test(context.Background()); err != nil {
		t.Fatal(err)
	}
	now := m.Status()
	if now.Settings.Topics || !now.TopicFallback || now.Revision == st.Revision || grant.Context.Err() == nil || h.settingsWrites.Load() != 0 {
		t.Fatal("external change left a stale grant or wrote remote settings")
	}
	_ = m.process(h.c, incoming(5, th, "retired topic"))
	_ = m.process(h.c, incoming(6, 0, "no private target"))
	if len(h.b.jobs) != 0 {
		t.Fatal("old selection carried over after topic support was lost")
	}
	h.topics.Store(true)
	if err := m.Configure(now.Revision, st.Settings, false); err != nil || !m.Status().Settings.Topics || h.settingsWrites.Load() != 0 {
		t.Fatal("manual activation was not detected")
	}
}

func TestTelegramLanguageAndOwnerRefresh(t *testing.T) {
	h := paired(t, false)
	m := h.m
	h.open(t, 4, h.b.rows[0])
	grant := m.Capture("a")
	key := h.button(t, 0, action{kind: "home"})
	st := m.Status()
	if m.SetStudioLanguage("auto") == nil || m.SetStudioLanguage("zh") != nil || m.Status().Revision != st.Revision {
		t.Fatal("invalid Studio sync")
	}
	if err := m.Test(context.Background()); err != nil {
		t.Fatal(err)
	}
	log := h.log()
	if !strings.Contains(log[len(log)-1].Text, "connection OK") {
		t.Fatal("explicit English overridden")
	}
	cfg := st.Settings
	cfg.Language = "auto"
	if err := m.Configure(st.Revision, cfg, false); err != nil {
		t.Fatal(err)
	}
	bad := incoming(5, 0, "/menu")
	bad.Message.From = user{ID: 98765, FirstName: "Not owner"}
	bad.Message.Chat.ID = 98765
	_ = m.process(h.c, bad)
	if m.Status().Account != st.Account {
		t.Fatal("another user changed owner label")
	}
	q := pressed(6, 0, key)
	q.Callback.From = user{ID: 12345, FirstName: "Name", Username: "user_name"}
	_ = m.process(h.c, q)
	log = h.log()
	if m.Status().Account != "Name @user_name · ID …2345" || !strings.Contains(log[len(log)-1].Text, "搜索") {
		t.Fatal("callback label, language or action lost")
	}
	if err := m.SetStudioLanguage("en"); err != nil {
		t.Fatal(err)
	}
	u := incoming(7, 0, "/menu")
	u.Message.From = user{ID: 12345}
	_ = m.process(h.c, u)
	log = h.log()
	if m.Status().Account != "Telegram ID …2345" || !strings.Contains(log[len(log)-1].Text, "Use /search") {
		t.Fatal("missing-name fallback or live language incorrect")
	}
	_ = m.process(h.c, incoming(8, 0, "continue"))
	if len(h.b.jobs) != 1 || h.b.jobs[0].Grant != grant {
		t.Fatal("presentation change lost the current target or grant")
	}
	cfg.Language = "zh"
	if err := m.Configure(m.Status().Revision, cfg, false); err != nil || m.Capture("a") != grant {
		t.Fatal("language override revoked active job")
	}
	m.Progress(h.b.jobs[0], 0, 2)
	log = h.log()
	if !strings.Contains(log[len(log)-1].Text, "工具调用") {
		t.Fatal("Chinese override lost")
	}
}

func TestTelegramLegacyLanguageMigration(t *testing.T) {
	h := paired(t, false)
	m := h.m
	m.Stop()
	data, err := os.ReadFile(m.file)
	if err != nil {
		t.Fatal(err)
	}
	legacy := strings.Replace(string(data), `"language":"en"`, `"english":true`, 1)
	if !strings.Contains(legacy, `"english":true`) {
		t.Fatal("missing legacy fixture")
	}
	if err := os.WriteFile(m.file, []byte(legacy), 0600); err != nil {
		t.Fatal(err)
	}
	restored := New(m.file, "host", h.b)
	defer restored.Stop()
	if restored.Status().Settings.Language != "auto" || restored.tr("zh", "en") != "zh" || restored.Capture("a") == nil {
		t.Fatal("old checkbox prevented language sync or dropped pairing")
	}
	if err := restored.SetStudioLanguage("en"); err != nil {
		t.Fatal(err)
	}
	restored.Stop()
	again := New(m.file, "host", h.b)
	defer again.Stop()
	if again.tr("zh", "en") != "en" {
		t.Fatal("last Studio language lost on restart")
	}
}

func TestTelegramFollowStudio(t *testing.T) {
	h := paired(t, false)
	m := h.m
	st := m.Status()
	cfg := st.Settings
	cfg.Dirs = []string{"a"}
	if err := m.Configure(st.Revision, cfg, false); err != nil {
		t.Fatal(err)
	}
	if m.Capture("b") != nil || m.Status().Settings.FollowStudio {
		t.Fatal("manual binding expanded")
	}
	a := m.Capture("a")
	cfg.FollowStudio = true
	cfg.Dirs = []string{"not-a-project"}
	if err := m.Configure(m.Status().Revision, cfg, false); err != nil {
		t.Fatal(err)
	}
	st = m.Status()
	if !st.Settings.FollowStudio || len(st.Settings.Dirs) != 2 || m.Capture("a") != a || m.Capture("b") == nil || m.Capture("not-a-project") != nil {
		t.Fatal("wrong derived scope")
	}
	b := m.Capture("b")
	m.mu.Lock()
	m.state.Threads[7] = Target{Dir: "b"}
	m.current = Target{Dir: "a"}
	m.syncStudioLocked([]Project{{"a", "same", "chat"}, {"b", "same", "hidden"}})
	if m.current.Dir != "a" || len(m.state.Threads) != 0 || b.Context.Err() == nil || m.Capture("b") != nil {
		t.Error("sync did not revoke precisely")
	}
	m.syncStudioLocked(nil)
	m.mu.Unlock()
	if m.Capture("a") != nil || a.Context.Err() == nil {
		t.Fatal("empty scope retained a grant")
	}
	st = m.Status()
	if m.Capture("b") == nil || m.Capture("b") == b {
		t.Fatal("new project missing or stale grant reused")
	}
	cfg.FollowStudio = false
	cfg.Dirs = []string{"b"}
	if err := m.Configure(st.Revision, cfg, false); err != nil {
		t.Fatal(err)
	}
	if len(m.Status().Settings.Dirs) != 1 || m.Capture("a") != nil {
		t.Fatal("manual selection ignored")
	}
}
