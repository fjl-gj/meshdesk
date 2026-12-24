package discovery

import (
	"database/sql"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	_ "modernc.org/sqlite"
)

type codexRolloutHint struct {
	id        string
	title     string
	updatedAt time.Time
	skip      bool
}

// Newer Codex versions keep the original .jsonl path in state_N.sqlite
// after compressing the rollout. Use it only as a hint for files found in
// sessions/, never as a source of paths to open. Older schemas fall back
// to reading the rollout header.
func codexRolloutHints(home string) map[string]codexRolloutHint {
	entries, _ := os.ReadDir(home)
	version := 0
	var path string
	for _, entry := range entries {
		name := entry.Name()
		if !strings.HasPrefix(name, "state_") || !strings.HasSuffix(name, ".sqlite") {
			continue
		}
		v, err := strconv.Atoi(strings.TrimSuffix(strings.TrimPrefix(name, "state_"), ".sqlite"))
		if err == nil && v > version {
			version, path = v, filepath.Join(home, name)
		}
	}
	if path == "" {
		return nil
	}
	u := url.URL{Path: filepath.ToSlash(path)}
	db, err := sql.Open("sqlite", "file:"+u.EscapedPath()+"?mode=ro")
	if err != nil {
		return nil
	}
	defer db.Close()
	rows, err := db.Query(`SELECT id, rollout_path, archived, thread_source, updated_at,
        CASE WHEN thread_source = 'user' THEN substr(title,1,256) ELSE '' END
        FROM threads`)
	if err != nil {
		return nil
	}
	defer rows.Close()
	hints := make(map[string]codexRolloutHint)
	for rows.Next() {
		var id, rollout, source, title string
		var archived int
		var updated int64
		if rows.Scan(&id, &rollout, &archived, &source, &updated, &title) != nil || id == "" {
			continue
		}
		name := strings.TrimSuffix(filepath.Base(rollout), ".zst")
		if !strings.HasSuffix(name, "-"+id+".jsonl") {
			continue
		}
		h := codexRolloutHint{id: id, skip: archived != 0 || source == "subagent" || source == "guardian_review"}
		if updated > 0 {
			h.updatedAt = time.Unix(updated, 0)
		}
		if !isInternalCodexTitle(title) {
			h.title = truncateTitle(title, 36)
		}
		hints[name+".zst"] = h
	}
	return hints
}
