package discovery

import (
	"database/sql"
	"encoding/json"
	"fmt"
	"net/url"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/security"
	_ "modernc.org/sqlite"
)

func antigravityWorkspaceDB(brainDir, origin string) (string, error) {
	if brainDir == "" || (origin != "cli" && origin != "desktop") {
		return "", fmt.Errorf("invalid Antigravity identity")
	}
	root := filepath.Dir(filepath.Clean(brainDir))
	if origin != antigravityOriginFromBrainDir(brainDir) {
		if origin != "cli" || !strings.EqualFold(filepath.Base(root), "antigravity") {
			return "", fmt.Errorf("unknown Antigravity data root")
		}
		root = filepath.Join(filepath.Dir(root), "antigravity-cli")
	}
	return filepath.Join(root, "conversation_summaries.db"), nil
}

// AntigravitySessionWorkspace checks only the pinned data root. An ACP
// session may precede its transcript and index. A missing row is therefore
// different from a database that exists but could not be checked.
func AntigravitySessionWorkspace(brainDir, origin, id string) (string, error) {
	reader := NewAntigravityWorkspaceReader(brainDir)
	defer reader.Close()
	return reader.Lookup(origin, id)
}

// AntigravityWorkspaceReader is scoped to one subscriber. Reuse the
// connection, never the result: a native workspace can change between
// consecutive events without a MeshDesk policy change. No transaction is
// held between calls, so the native application can continue to write.
type AntigravityWorkspaceReader struct {
	brainDir string
	indexes  map[string]workspaceIndex
}

type workspaceIndex struct {
	info os.FileInfo
	db   *sql.DB
}

func NewAntigravityWorkspaceReader(brainDir string) *AntigravityWorkspaceReader {
	return &AntigravityWorkspaceReader{brainDir: brainDir, indexes: make(map[string]workspaceIndex)}
}

func (r *AntigravityWorkspaceReader) Close() {
	for _, index := range r.indexes {
		index.db.Close()
	}
	clear(r.indexes)
}

func (r *AntigravityWorkspaceReader) Lookup(origin, id string) (string, error) {
	if !validAntigravityID(id) {
		return "", fmt.Errorf("invalid Antigravity identity")
	}
	path, err := antigravityWorkspaceDB(r.brainDir, origin)
	if err != nil {
		return "", err
	}
	info, err := os.Stat(path)
	if os.IsNotExist(err) {
		return "", nil
	} else if err != nil {
		return "", err
	}
	index, ok := r.indexes[origin]
	if !ok || !os.SameFile(index.info, info) {
		if ok {
			index.db.Close()
			delete(r.indexes, origin)
		}
		db, err := sql.Open("sqlite", antigravityDBURL(path))
		if err != nil {
			return "", err
		}
		index = workspaceIndex{info: info, db: db}
		r.indexes[origin] = index
	}
	var uris sql.NullString
	var active bool
	err = index.db.QueryRow(`SELECT workspace_uris,
		CASE WHEN parent_conversation_id = '' AND nesting_depth = 0 AND killed = 0 THEN 1 ELSE 0 END
		FROM conversation_summaries WHERE conversation_id = ? LIMIT 1`, id).Scan(&uris, &active)
	if err == sql.ErrNoRows {
		return "", nil
	}
	if err != nil {
		return "", err
	}
	if !active {
		return "", fmt.Errorf("not an active root conversation")
	}
	dir, _ := parseWorkspaceURIs(uris.String)
	if dir == "" {
		return "", fmt.Errorf("indexed conversation has no usable workspace")
	}
	return dir, nil
}

// AntigravityWorkspaceLookup returns a per-catalog reader. Do not reuse it
// across requests: the native indexes can move while the UI cache is warm.
// At most two scans are needed, independent of the number of sessions.
func AntigravityWorkspaceLookup(brainDir string) func(string, string) (string, error) {
	indexes := map[string]map[string]agySummaryRow{}
	return func(origin, id string) (string, error) {
		if !validAntigravityID(id) {
			return "", fmt.Errorf("invalid Antigravity identity")
		}
		index, ok := indexes[origin]
		if !ok {
			path, err := antigravityWorkspaceDB(brainDir, origin)
			if err != nil {
				return "", err
			}
			if _, err := os.Stat(path); os.IsNotExist(err) {
				index = map[string]agySummaryRow{}
			} else {
				index = antigravityIndex(filepath.Join(filepath.Dir(path), "brain"))
			}
			indexes[origin] = index
		}
		if index == nil {
			return "", fmt.Errorf("Antigravity index unavailable")
		}
		row, found := index[id]
		if found && (row.Excluded || row.Workdir == "") {
			return "", fmt.Errorf("no unique active workspace")
		}
		return row.Workdir, nil
	}
}

type agySummaryRow struct {
	Excluded    bool
	ID          string
	Title       string
	ProjectName string
	Workdir     string
	Running     bool
	UpdatedAt   time.Time
}

func antigravityDBURL(path string) string {
	// A literal # or ? in a local path must not truncate SQLite's URI.
	local := filepath.ToSlash(path)
	if filepath.IsAbs(path) && !strings.HasPrefix(local, "/") {
		local = "/" + local
	}
	u := url.URL{Scheme: "file", Path: local, RawQuery: "mode=ro&_pragma=busy_timeout(2000)"}
	return u.String()
}

// Missing rows can be awaiting indexing. Keep explicit exclusions distinct
// so a transcript scan cannot resurrect a deleted or nested conversation.
func antigravityIndex(brainDir string) map[string]agySummaryRow {
	dbPath := filepath.Join(filepath.Dir(brainDir), "conversation_summaries.db")
	if _, err := os.Stat(dbPath); err != nil {
		return nil
	}
	dsn := antigravityDBURL(dbPath)
	db, err := sql.Open("sqlite", dsn)
	if err != nil {
		return nil
	}
	defer db.Close()

	rows, err := db.Query(`
		SELECT conversation_id, title, workspace_uris, status, last_modified_time,
		    CASE WHEN parent_conversation_id = '' AND nesting_depth = 0 AND killed = 0 THEN 0 ELSE 1 END
		FROM conversation_summaries`)
	if err != nil {
		return nil
	}
	defer rows.Close()

	out := make(map[string]agySummaryRow)
	for rows.Next() {
		var id string
		var title, urisJSON, status sql.NullString
		var excluded bool
		var rawTime any
		if rows.Scan(&id, &title, &urisJSON, &status, &rawTime, &excluded) != nil {
			return nil
		}
		if excluded {
			out[id] = agySummaryRow{ID: id, Excluded: true}
			continue
		}
		workdir, proj := parseWorkspaceURIs(urisJSON.String)
		out[id] = agySummaryRow{
			ID:          id,
			Title:       strings.TrimSpace(title.String),
			ProjectName: proj,
			Workdir:     workdir,
			Running:     status.String == "CASCADE_RUN_STATUS_RUNNING",
			UpdatedAt:   parseDBTime(rawTime),
		}
	}
	if rows.Err() != nil {
		return nil
	}
	return out
}

func queryAntigravitySummaryByID(brainDir, rawID string) (agySummaryRow, bool) {
	dbPath := filepath.Join(filepath.Dir(brainDir), "conversation_summaries.db")
	if _, err := os.Stat(dbPath); err != nil {
		return agySummaryRow{}, false
	}
	dsn := antigravityDBURL(dbPath)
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
		WHERE conversation_id = ? AND parent_conversation_id = '' AND nesting_depth = 0 AND killed = 0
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
	// A turn has one pinned project and one permission ceiling. Accept
	// duplicate spellings of that directory, never a list whose first
	// entry alone would decide which project's grant covers every root.
	var identity string
	for _, uri := range uris {
		dir := workspaceURIPath(uri)
		if dir == "" {
			return "", "未分组"
		}
		if len(uris) > 1 {
			key, err := security.CanonicalPath(dir)
			if err != nil {
				return "", "未分组"
			}
			if runtime.GOOS == "windows" {
				key = strings.ToLower(key)
			}
			if identity != "" && identity != key {
				return "", "未分组"
			}
			identity = key
		}
		workdir = dir
	}
	return workdir, projectNameFromPath(workdir)
}

func workspaceURIPath(uri string) string {
	u, err := url.Parse(uri)
	if err != nil || u.Scheme != "file" || u.User != nil || u.RawQuery != "" || u.Fragment != "" ||
		(u.Host != "" && !strings.EqualFold(u.Host, "localhost")) || strings.ContainsRune(u.Path, 0) {
		return ""
	}
	decoded := u.Path // url.Parse has already unescaped the local path once.
	// Windows file:///e:/apps/... -> e:/apps/...
	if len(decoded) >= 3 && decoded[0] == '/' && decoded[2] == ':' {
		decoded = decoded[1:]
	}
	workdir := filepath.FromSlash(decoded)
	if !filepath.IsAbs(workdir) {
		return ""
	}
	return filepath.Clean(workdir)
}

func parseDBTime(v any) time.Time {
	switch t := v.(type) {
	case time.Time:
		return t
	case int:
		return parseDBTime(int64(t))
	case int64:
		if t > 0 && t < 1e11 {
			return time.Unix(t, 0)
		}
		if t >= 1e11 && t < 1e14 {
			return time.UnixMilli(t)
		}
	case []byte:
		return parseDBTime(string(t))
	case string:
		t = strings.TrimSpace(t)
		if n, err := strconv.ParseInt(t, 10, 64); err == nil {
			return parseDBTime(n)
		}
		for _, layout := range []string{time.RFC3339Nano, time.RFC3339, "2006-01-02 15:04:05.999999999-07:00", "2006-01-02 15:04:05"} {
			if parsed, err := time.Parse(layout, t); err == nil {
				return parsed
			}
		}
	}
	return time.Time{}
}
