package server

import (
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/discovery"
)

func TestProjectFirstInstallChatOnly(t *testing.T) {
	s, _, _, _, dir := newPolicyFixture(t)
	dir = canonicalDir(dir)
	s.store.Create("unit", "chat only", dir, "")
	if err := s.InitializeSessionDefaults(); err != nil {
		t.Fatal(err)
	}
	if _, err := s.projectDir(dir, chat); err != nil {
		t.Fatal(err)
	}
	if _, err := s.projectDir(dir, control); err == nil {
		t.Fatal("first run granted edits")
	}
	if err := s.setSessionAccess("manual"); err != nil {
		t.Fatal(err)
	}
	if err := s.InitializeSessionDefaults(); err != nil || s.sessionAccessMode() != "manual" {
		t.Fatal("lost existing manual settings")
	}
}

func TestProjectSessionAccessAllChannels(t *testing.T) {
	s, _, a, b, out := newPolicyFixture(t)
	out = canonicalDir(out)
	first := s.store.Create("unit", "discovered", out, "")
	s.store.Create("unit", "private", a, "")
	s.store.Create("unit", "view only", b, "")
	if err := s.setAccess(a, "hidden"); err != nil {
		t.Fatal(err)
	}
	if err := s.setAccess(b, "view"); err != nil {
		t.Fatal(err)
	}
	backend := &chatBackend{s}
	if backend.Access(out) != "locked" {
		t.Fatal("old installations must remain manual")
	}
	if err := s.setSessionAccess("chat"); err != nil {
		t.Fatal(err)
	}
	if err := s.setSessionAccess("all"); err == nil {
		t.Fatal("unknown mode accepted")
	}
	for _, mobile := range []bool{false, true} {
		if got := policyRequest(s, mobile, "GET", first.ID); got.Code != 200 {
			t.Fatalf("mobile=%t status=%d", mobile, got.Code)
		}
		if got := policyRequest(s, mobile, "POST", first.ID+"/cancel"); got.Code != 403 {
			t.Fatal("read-only session allowed cancellation")
		}
	}
	if ref, ok := backend.ResolveSession(first.ID); !ok || !ref.CanChat || ref.Access != "chat" {
		t.Fatalf("wechat %+v", ref)
	}
	found := false
	for _, p := range backend.Projects() {
		if p.Dir == canonicalDir(a) {
			t.Fatal("hidden project exported")
		}
		if p.Dir == out && p.Access == "chat" {
			found = true
		}
	}
	if dirs := s.autoSessionDirs(); len(dirs) != 1 || dirs[0] != out {
		t.Fatalf("unexpected picker directories: %v", dirs)
	}
	if !found {
		t.Fatal("Telegram missing discovered project")
	}
	if _, err := s.newSessionDir(out, chat); err != nil {
		t.Fatal(err)
	}
	if _, err := s.projectDir(out, control); err == nil {
		t.Fatal("chat elevated")
	}
	clone := &Server{store: s.store, allowedDirs: s.getAllowedDirs()}
	clone.loadAccessLocked(s.accessPath)
	if _, err := clone.projectDir(out, chat); err != nil {
		t.Fatal("cold start", err)
	}
	if err := s.setSessionAccess("control"); err != nil {
		t.Fatal(err)
	}
	if backend.Access(out) != "control" || backend.Access(canonicalDir(a)) != "hidden" || backend.Access(canonicalDir(b)) != "view" {
		t.Fatal("explicit rules lost")
	}
	for _, dir := range []string{filepath.Dir(out), filepath.Join(out, "src"), t.TempDir()} {
		if _, err := s.projectDir(dir, view); err == nil {
			t.Fatal("implicit ancestor, descendant or unrelated project", dir)
		}
	}
	if _, err := s.newProjectDir(out, chat); err == nil {
		t.Fatal("external API expanded")
	}
	if _, err := s.explicitDir(out, control); err == nil {
		t.Fatal("terminal expanded")
	}
	if !s.removeAllowedDir(b) || backend.Access(canonicalDir(b)) != "locked" {
		t.Fatal("removed project implicitly reactivated")
	}
	clone = &Server{store: s.store, allowedDirs: s.getAllowedDirs()}
	clone.loadAccessLocked(s.accessPath)
	if _, err := clone.projectDir(b, view); err == nil {
		t.Fatal("removed project reactivated on restart")
	}
	if err := s.setSessionAccess("manual"); err != nil || backend.Access(out) != "locked" {
		t.Fatal("manual reset failed", err)
	}
}

func TestProjectSessionAccessLocalOnly(t *testing.T) {
	s, _, _, _, _ := newPolicyFixture(t)
	s.localToken = "fixture"
	for _, tt := range []struct {
		addr, token string
		code        int
	}{
		{"127.0.0.1:9000", "", 403}, {"192.0.2.1:9999", "fixture", 403}, {"127.0.0.1:9000", "fixture", 200},
	} {
		r := httptest.NewRequest("POST", "http://127.0.0.1:7890/local/session-access", strings.NewReader(`{"mode":"chat"}`))
		r.RemoteAddr = tt.addr
		r.Header.Set("X-MeshDesk-Local-Token", tt.token)
		w := httptest.NewRecorder()
		s.ServeHTTP(w, r)
		if w.Code != tt.code {
			t.Fatalf("got %d want %d", w.Code, tt.code)
		}
	}
}
func TestProjectSessionAccessCatalogBounds(t *testing.T) {
	home, _ := os.UserHomeDir()
	d := t.TempDir()
	rows := []discovery.SessionSummary{{ID: "no provider", Workdir: d}}
	for _, bad := range []string{"", home, filepath.VolumeName(d) + string(filepath.Separator), "relative", filepath.Join(d, "missing")} {
		rows = append(rows, discovery.SessionSummary{ID: "unit", ProviderID: "unit", Workdir: bad})
	}
	if len(catalogDirs(rows)) != 0 {
		t.Fatal("unexpected implicit root")
	}
}
func TestProjectSessionAccessRevokesActiveAndQueued(t *testing.T) {
	s, agent, _, _, out := newPolicyFixture(t)
	out = canonicalDir(out)
	id := s.store.Create("unit", "test", out, "").ID
	if err := s.setSessionAccess("chat"); err != nil {
		t.Fatal(err)
	}
	d, _ := s.loadAnySession(id)
	run, _, _ := s.dispatchOrEnqueueTurn(id, d, agent, out, "first", "", "", "desktop")
	if run == nil || run.required != chat {
		t.Fatal("expected read-only execution")
	}
	select {
	case <-agent.started:
	case <-time.After(3 * time.Second):
		t.Fatal("read-only turn blocked")
	}
	if _, queued, _ := s.dispatchOrEnqueueTurn(id, d, agent, out, "second", "", "", "mobile"); !queued {
		t.Fatal("missing queued turn")
	}
	if err := s.setSessionAccess("manual"); err != nil {
		t.Fatal(err)
	}
	waitRunEnd(t, s, id)
	if len(s.listQueue(id)) != 0 {
		t.Fatal("queue retained")
	}
}

func TestProjectSessionAccessMissingWorkdirs(t *testing.T) {
	s, _, _, _, out := newPolicyFixture(t)
	if err := s.setSessionAccess("chat"); err != nil {
		t.Fatal(err)
	}
	home, _ := os.UserHomeDir()
	for _, tc := range []struct{ dir, reason string }{
		{"", "缺少项目目录"}, {canonicalDir(home), "主目录不能自动授权"}, {filepath.Join(out, "absent"), "项目目录不可用"},
	} {
		rows := s.visibleSessions([]discovery.SessionSummary{{ID: "one", ProviderID: "unit", Workdir: tc.dir, Title: "private"}})
		if len(rows) != 1 || rows[0].ProjectAccess != "locked" || rows[0].Workdir != "" || strings.Contains(rows[0].Title, "private") || !strings.Contains(rows[0].Title, tc.reason) {
			t.Fatalf("unexpected placeholder %+v", rows)
		}
	}
}
