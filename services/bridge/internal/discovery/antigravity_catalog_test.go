package discovery

import (
	"database/sql"
	"encoding/json"
	"fmt"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestAntigravityUnlimitedSQLAndWorkspaceIdentity(t *testing.T) {
	root := filepath.Join(t.TempDir(), "team#1")
	if err := os.Mkdir(root, 0700); err != nil {
		t.Fatal(err)
	}
	brain := filepath.Join(root, "brain")
	db, err := sql.Open("sqlite", filepath.Join(root, "conversation_summaries.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if _, err := db.Exec("CREATE TABLE conversation_summaries(conversation_id, title, workspace_uris, status, last_modified_time, parent_conversation_id, nesting_depth, killed)"); err != nil {
		t.Fatal(err)
	}
	tx, err := db.Begin()
	if err != nil {
		t.Fatal(err)
	}
	for i := 0; i < 70; i++ {
		if _, err := tx.Exec("INSERT INTO conversation_summaries VALUES(?, 'title', '[]', '', ?, '', 0, 0)", fmt.Sprint(i), i); err != nil {
			t.Fatal(err)
		}
	}
	if err := tx.Commit(); err != nil {
		t.Fatal(err)
	}
	if got := len(antigravityIndex(brain)); got != 70 {
		t.Fatalf("SQL catalog size %d", got)
	}
	for i := 0; i < 6; i++ {
		dir := filepath.Join(brain, fmt.Sprint(i), ".system_generated", "logs")
		if err := os.MkdirAll(dir, 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(dir, "transcript.jsonl"), []byte("{}\n"), 0600); err != nil {
			t.Fatal(err)
		}
	}
	if got := len(ListAntigravitySessions(brain, 4)); got != 4 {
		t.Fatalf("explicit limit ignored: %d", got)
	}
	project := filepath.Join(root, "project%20name")
	raw, _ := json.Marshal([]string{(&url.URL{Scheme: "file", Path: "/" + strings.TrimPrefix(filepath.ToSlash(project), "/")}).String()})
	if dir, _ := parseWorkspaceURIs(string(raw)); dir != project {
		t.Fatalf("path decoded twice: %q", dir)
	}
	for _, uri := range []string{`["ssh://server/workspace"]`, `["file://host/workspace"]`, `["file:relative"]`, "[]"} {
		if dir, _ := parseWorkspaceURIs(uri); dir != "" {
			t.Fatalf("unknown workspace granted %q", dir)
		}
	}
}

func TestAntigravityPartialIndexPreservesUnindexedRoots(t *testing.T) {
	root := t.TempDir()
	brain := filepath.Join(root, "brain")
	for i, id := range []string{"alpha", "beta", "child", "removed"} {
		dir := filepath.Join(brain, id, ".system_generated", "logs")
		if err := os.MkdirAll(dir, 0700); err != nil {
			t.Fatal(err)
		}
		tr := filepath.Join(dir, "transcript.jsonl")
		if err := os.WriteFile(tr, []byte("{\"type\":\"USER_INPUT\",\"content\":\"sample\"}\n"), 0600); err != nil {
			t.Fatal(err)
		}
		when := time.Now().Add(time.Duration(i-8) * time.Hour)
		if err := os.Chtimes(tr, when, when); err != nil {
			t.Fatal(err)
		}
	}
	db, err := sql.Open("sqlite", filepath.Join(root, "conversation_summaries.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if _, err = db.Exec(`CREATE TABLE conversation_summaries(conversation_id, title, workspace_uris, status, last_modified_time, parent_conversation_id, nesting_depth, killed);
		INSERT INTO conversation_summaries VALUES ('alpha','indexed','[]','',1,'',0,0), ('child','child','[]','',5,'alpha',1,0), ('removed','removed','[]','',6,'',0,1), ('missing','missing','[]','',7,'',0,0)`); err != nil {
		t.Fatal(err)
	}
	rows := ListAntigravitySessions(brain, 0)
	if len(rows) != 2 || rows[0].RemoteSessionID != "beta" || rows[1].Title != "indexed" || rows[0].Workdir != "" || rows[0].ProjectName != "未分组" || rows[0].OriginForm != "desktop" {
		t.Fatalf("partial index: %+v", rows)
	}
	if top := ListAntigravitySessions(brain, 1); len(top) != 1 || top[0].ID != rows[0].ID {
		t.Fatalf("limit before merge: %+v", top)
	}
	if _, err = db.Exec("INSERT INTO conversation_summaries VALUES ('beta','now indexed','[]','',2,'',0,0)"); err != nil {
		t.Fatal(err)
	}
	if after := ListAntigravitySessions(brain, 0); len(after) != 2 || after[0].ID != rows[0].ID || after[0].Title != "now indexed" {
		t.Fatalf("index catch-up: %+v", after)
	}
}

func TestAntigravityCLIArtifactOrigin(t *testing.T) {
	root := t.TempDir()
	brain := filepath.Join(root, "antigravity", "brain")
	cli := filepath.Join(root, "antigravity-cli", "brain", "sample")
	dir := filepath.Join(cli, ".system_generated", "logs")
	if err := os.MkdirAll(dir, 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "transcript.jsonl"), []byte("{}\n"), 0600); err != nil {
		t.Fatal(err)
	}
	if got, err := AntigravitySessionDir(brain, "sample"); err != nil || got != cli {
		t.Fatalf("wrong artifact root: %q %v", got, err)
	}
	if d, err := LoadAntigravitySession(brain, "sample"); err != nil || d.OriginForm != "cli" || d.Workdir != "" {
		t.Fatalf("wrong session origin: %+v %v", d, err)
	}
}

func TestAntigravityIndependentHistoriesAndLegacyLinks(t *testing.T) {
	root := t.TempDir()
	brain := filepath.Join(root, "antigravity", "brain")
	for _, name := range []string{"antigravity-cli", "antigravity"} {
		dir := filepath.Join(root, name, "brain", "same")
		logs := filepath.Join(dir, ".system_generated", "logs")
		if err := os.MkdirAll(logs, 0700); err != nil {
			t.Fatal(err)
		}
		raw := fmt.Sprintf("{\"type\":\"USER_INPUT\",\"content\":%q}\n", name)
		if err := os.WriteFile(filepath.Join(logs, "transcript.jsonl"), []byte(raw), 0600); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(dir, "task.md"), []byte(name), 0600); err != nil {
			t.Fatal(err)
		}
		if name == "antigravity-cli" {
			d, err := LoadAntigravitySession(brain, "same")
			if err != nil || d.ID != "agy_~cli~same" {
				t.Fatalf("unique legacy link: %+v %v", d, err)
			}
			if _, err := LoadAntigravitySession(brain, "~desktop~same"); err == nil {
				t.Fatal("missing desktop history must not fall through to cli")
			}
		}
	}
	if _, err := LoadAntigravitySession(brain, "same"); err != ErrAmbiguousAntigravitySession {
		t.Fatalf("legacy link resolved an ambiguous history: %v", err)
	}
	if _, err := AntigravitySessionDir(brain, "same"); err != ErrAmbiguousAntigravitySession {
		t.Fatal("ambiguous artifact lookup")
	}
	rows := ListAntigravitySessions(brain, 0)
	if len(rows) != 2 || rows[0].ID == rows[1].ID {
		t.Fatalf("independent histories were merged: %+v", rows)
	}
	for _, row := range rows {
		key := strings.TrimPrefix(row.ID, "agy_")
		d, err := LoadAntigravitySession(brain, key)
		if err != nil || d.ID != row.ID || d.RemoteSessionID != "same" || d.OriginForm != row.OriginForm {
			t.Fatalf("detail: %+v %v", d, err)
		}
		dir, err := AntigravitySessionDir(brain, key)
		if err != nil {
			t.Fatal(err)
		}
		data, err := os.ReadFile(filepath.Join(dir, "task.md"))
		want := map[string]string{"cli": "antigravity-cli", "desktop": "antigravity"}[row.OriginForm]
		if err != nil || string(data) != want || d.Title != want {
			t.Fatalf("wrong history or artifact %q %q for %s", data, d.Title, row.ID)
		}
	}
}

func TestAntigravityPhysicalMirrorAndTimestamps(t *testing.T) {
	if !parseDBTime("invalid").IsZero() || !parseDBTime(nil).IsZero() ||
		!parseDBTime(int64(1700000000)).Equal(time.Unix(1700000000, 0)) ||
		!parseDBTime("1700000000123").Equal(time.UnixMilli(1700000000123)) {
		t.Fatal("wrong database timestamp")
	}
	root := t.TempDir()
	brain := filepath.Join(root, "antigravity", "brain")
	file := func(name string) string {
		dir := filepath.Join(root, name, "brain", "shared", ".system_generated", "logs")
		if err := os.MkdirAll(dir, 0700); err != nil {
			t.Fatal(err)
		}
		return filepath.Join(dir, "transcript.jsonl")
	}
	a, b := file("antigravity"), file("antigravity-cli")
	if err := os.WriteFile(a, []byte("{}\n"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Link(a, b); err != nil {
		t.Skipf("hard links unavailable: %v", err)
	}
	if rows := ListAntigravitySessions(brain, 0); len(rows) != 1 {
		t.Fatal("duplicate mirror")
	}
	for _, suffix := range []string{"shared", "~cli~shared", "~desktop~shared"} {
		d, err := LoadAntigravitySession(brain, suffix)
		if err != nil || d.ID != "agy_~desktop~shared" {
			t.Fatalf("split physical mirror: %+v %v", d, err)
		}
	}
}
