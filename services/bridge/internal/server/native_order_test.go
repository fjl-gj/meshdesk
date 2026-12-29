package server

import (
	"database/sql"
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/discovery"
)

func TestProjectSidebarNativeOrder(t *testing.T) {
	dir := t.TempDir()
	p1, p2 := filepath.Join(dir, "one"), filepath.Join(dir, "two")
	path := filepath.Join(dir, ".codex-global-state.sqlite")
	db, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if _, err = db.Exec("CREATE TABLE settings(scope TEXT,key TEXT,value TEXT)"); err != nil {
		t.Fatal(err)
	}
	for name, setting := range map[string]any{
		"project-order":                    []string{"one", "two"},
		"unified-sidebar-project-order-v1": []string{"codex:project:two", "codex:project:one"},
		"local-projects":                   map[string]any{"one": map[string]any{"rootPaths": []string{p1}}, "two": map[string]any{"rootPaths": []string{p2}}},
		"pinned-thread-ids":                []string{"pinned"},
	} {
		v, _ := json.Marshal(setting)
		if _, err = db.Exec("INSERT INTO settings VALUES ('local',?,?)", name, string(v)); err != nil {
			t.Fatal(err)
		}
	}
	s := Server{codexIdx: discovery.NewCodexIndex(filepath.Join(dir, "sessions"))}
	rows := []discovery.SessionSummary{
		{ProviderID: "codex", OriginForm: "desktop", Workdir: p1, RemoteSessionID: "pinned"},
		{ProviderID: "codex", OriginForm: "cli", Workdir: p2},
		{ProviderID: "codex", OriginForm: "cli", Workdir: filepath.Join(p2, "one")},
	}
	for _, stage := range []string{"normal", "unreadable"} {
		s.applyNativeOrder(rows)
		if rows[0].ProjectOrder == nil || *rows[0].ProjectOrder != 1 || rows[1].ProjectOrder == nil || *rows[1].ProjectOrder != 0 || rows[0].ThreadOrder == nil || *rows[0].ThreadOrder != 0 || rows[2].ProjectOrder != nil {
			t.Fatalf("unexpected %s ranks: %+v", stage, rows)
		}
		if stage == "normal" {
			if _, err = db.Exec("ALTER TABLE settings RENAME TO unavailable"); err != nil {
				t.Fatal(err)
			}
			s.sidebars.checked = s.sidebars.checked.Add(-time.Minute)
			for i := range rows {
				rows[i].ProjectOrder = nil
				rows[i].ThreadOrder = nil
			}
		}
	}
	if _, err = db.Exec("ALTER TABLE unavailable RENAME TO settings"); err != nil {
		t.Fatal(err)
	}
	if _, err = db.Exec(`UPDATE settings SET value='["codex:project:one","codex:project:two"]' WHERE key='unified-sidebar-project-order-v1'`); err != nil {
		t.Fatal(err)
	}
	s.sidebars.checked = s.sidebars.checked.Add(-time.Minute)
	s.applyNativeOrder(rows)
	if rows[0].ProjectOrder == nil || *rows[0].ProjectOrder != 0 || rows[1].ProjectOrder == nil || *rows[1].ProjectOrder != 1 {
		t.Fatal("did not pick up the reordered sidebar after database recovery")
	}
}

func TestProjectSidebarVisibleRanks(t *testing.T) {
	a, b := 13, 8
	rows := []discovery.SessionSummary{
		{ProviderID: "codex", Workdir: "a", ProjectOrder: &a, ThreadOrder: &b},
		{ProviderID: "codex", Workdir: "b", ProjectOrder: &b},
		{ProviderID: "codex", Workdir: "a", ProjectOrder: &a, ThreadOrder: &a},
		{ProviderID: "antigravity", Workdir: "a", ProjectOrder: &a, ThreadOrder: &a},
	}
	compactNativeRanks(rows)
	if *rows[0].ProjectOrder != 1 || *rows[1].ProjectOrder != 0 || *rows[2].ProjectOrder != 1 || *rows[3].ProjectOrder != 0 ||
		*rows[0].ThreadOrder != 0 || *rows[2].ThreadOrder != 1 || *rows[3].ThreadOrder != 0 || a != 13 || b != 8 {
		t.Fatal("ranks must be relative, preserve ties and never mutate shared metadata")
	}
}

func TestProjectSidebarAntigravity(t *testing.T) {
	dir := t.TempDir()
	if err := os.MkdirAll(filepath.Join(dir, "Antigravity"), 0700); err != nil {
		t.Fatal(err)
	}
	data, _ := json.Marshal(map[string]string{"projectsOrder": `["a","b","c"]`})
	if err := os.WriteFile(filepath.Join(dir, "Antigravity", "app_storage.json"), data, 0600); err != nil {
		t.Fatal(err)
	}
	db, err := sql.Open("sqlite", filepath.Join(dir, "conversation_summaries.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if _, err := db.Exec(`CREATE TABLE conversation_summaries(conversation_id,project_id,pinned,nesting_depth,killed);
	    INSERT INTO conversation_summaries VALUES ('desktop','b',1,0,0),('cli','a',1,0,0),('other','c',0,0,0)`); err != nil {
		t.Fatal(err)
	}
	ranks, ok := discovery.AntigravitySidebar(filepath.Join(dir, "brain"), dir)
	if !ok {
		t.Fatal("sidebar not read")
	}
	c := nativeOrderCache{agy: ranks}
	rows := []discovery.SessionSummary{
		{ProviderID: "antigravity", OriginForm: "desktop", Workdir: "x", RemoteSessionID: "desktop"},
		{ProviderID: "antigravity", OriginForm: "cli", Workdir: "x", RemoteSessionID: "cli"},
		{ProviderID: "antigravity", OriginForm: "cli", Workdir: "y", RemoteSessionID: "cli"},
	}
	c.assign(rows)
	if rows[0].ThreadOrder == nil || rows[1].ThreadOrder != nil || rows[1].ProjectOrder == nil || *rows[1].ProjectOrder != 1 || rows[2].ProjectOrder != nil {
		t.Fatalf("unexpected ranks %+v", rows)
	}
	rows = append(rows, discovery.SessionSummary{ProviderID: "antigravity", OriginForm: "desktop", Workdir: "x", RemoteSessionID: "other"})
	for i := range rows {
		rows[i].ProjectOrder = nil
	}
	c.assign(rows)
	if rows[1].ProjectOrder != nil {
		t.Fatal("ambiguous directory should not inherit a rank")
	}
}
