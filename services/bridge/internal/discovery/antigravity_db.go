package discovery

import (
	"database/sql"
	"encoding/json"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"time"

	_ "modernc.org/sqlite"
)

type agySummaryRow struct {
	ID          string
	Title       string
	ProjectName string
	Workdir     string
	Running     bool
	UpdatedAt   time.Time
}

func queryAntigravitySummaries(brainDir string, limit int) []agySummaryRow {
	dbPath := filepath.Join(filepath.Dir(brainDir), "conversation_summaries.db")
	if _, err := os.Stat(dbPath); err != nil {
		return nil
	}
	dsn := "file:" + filepath.ToSlash(dbPath) + "?mode=ro&_pragma=busy_timeout(2000)"
	db, err := sql.Open("sqlite", dsn)
	if err != nil {
		return nil
	}
	defer db.Close()

	if limit <= 0 {
		limit = 40
	}
	rows, err := db.Query(`
		SELECT conversation_id, title, workspace_uris, status, last_modified_time
		FROM conversation_summaries
		WHERE parent_conversation_id = '' AND nesting_depth = 0 AND killed = 0
		ORDER BY last_modified_time DESC
		LIMIT ?`, limit)
	if err != nil {
		return nil
	}
	defer rows.Close()

	var out []agySummaryRow
	for rows.Next() {
		var id, title, urisJSON, status string
		var rawTime any
		if rows.Scan(&id, &title, &urisJSON, &status, &rawTime) != nil {
			continue
		}
		workdir, proj := parseWorkspaceURIs(urisJSON)
		out = append(out, agySummaryRow{
			ID:          id,
			Title:       strings.TrimSpace(title),
			ProjectName: proj,
			Workdir:     workdir,
			Running:     status == "CASCADE_RUN_STATUS_RUNNING",
			UpdatedAt:   parseDBTime(rawTime),
		})
	}
	return out
}

func queryAntigravitySummaryByID(brainDir, rawID string) (agySummaryRow, bool) {
	dbPath := filepath.Join(filepath.Dir(brainDir), "conversation_summaries.db")
	if _, err := os.Stat(dbPath); err != nil {
		return agySummaryRow{}, false
	}
	dsn := "file:" + filepath.ToSlash(dbPath) + "?mode=ro&_pragma=busy_timeout(2000)"
	db, err := sql.Open("sqlite", dsn)
	if err != nil {
		return agySummaryRow{}, false
	}
	defer db.Close()

	var id, title, urisJSON, status string
	var rawTime any
	err = db.QueryRow(`
		SELECT conversation_id, title, workspace_uris, status, last_modified_time
		FROM conversation_summaries
		WHERE conversation_id = ?
		LIMIT 1`, rawID).Scan(&id, &title, &urisJSON, &status, &rawTime)
	if err != nil {
		return agySummaryRow{}, false
	}
	workdir, proj := parseWorkspaceURIs(urisJSON)
	return agySummaryRow{
		ID:          id,
		Title:       strings.TrimSpace(title),
		ProjectName: proj,
		Workdir:     workdir,
		Running:     status == "CASCADE_RUN_STATUS_RUNNING",
		UpdatedAt:   parseDBTime(rawTime),
	}, true
}

func parseWorkspaceURIs(raw string) (workdir, projectName string) {
	var uris []string
	if json.Unmarshal([]byte(raw), &uris) != nil || len(uris) == 0 {
		return "", "未分组"
	}
	u, err := url.Parse(uris[0])
	if err != nil {
		return "", "未分组"
	}
	decoded, err := url.PathUnescape(u.Path)
	if err != nil {
		decoded = u.Path
	}
	// Windows file:///e:/apps/... -> e:/apps/...
	if len(decoded) >= 3 && decoded[0] == '/' && decoded[2] == ':' {
		decoded = decoded[1:]
	}
	workdir = filepath.FromSlash(decoded)
	return workdir, projectNameFromPath(workdir)
}

func parseDBTime(v any) time.Time {
	switch t := v.(type) {
	case time.Time:
		return t
	case string:
		for _, layout := range []string{time.RFC3339Nano, time.RFC3339, "2006-01-02 15:04:05.999999999-07:00", "2006-01-02 15:04:05"} {
			if parsed, err := time.Parse(layout, t); err == nil {
				return parsed
			}
		}
	}
	return time.Now()
}
