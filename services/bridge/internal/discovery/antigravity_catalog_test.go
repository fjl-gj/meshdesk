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
	if got := len(queryAntigravitySummaries(brain, 0)); got != 70 {
		t.Fatalf("SQL catalog size %d", got)
	}
	if got := len(queryAntigravitySummaries(brain, 4)); got != 4 {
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
