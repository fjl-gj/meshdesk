package discovery

import (
	"context"
	"database/sql"
	"encoding/json"
	"io"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// Sidebar is a display hint only. It must not select a directory, thread or runtime.
type Sidebar struct {
	Roots    map[string]int
	Threads  map[string]int
	Projects map[string]int // Antigravity desktop thread -> project position
}

// Native state is maintained by independent apps. Missing, busy or newer formats
// should never prevent a catalog refresh or write anything to the native store.
func sidebarDB(path string, read func(context.Context, *sql.DB) bool) bool {
	if st, err := os.Stat(path); err != nil || !st.Mode().IsRegular() {
		return false
	}
	p := filepath.ToSlash(path)
	if !strings.HasPrefix(p, "/") {
		p = "/" + p
	}
	u := url.URL{Scheme: "file", Path: p, RawQuery: "mode=ro&_pragma=busy_timeout(50)"}
	db, err := sql.Open("sqlite", u.String())
	if err != nil {
		return false
	}
	defer db.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 250*time.Millisecond)
	defer cancel()
	return read(ctx, db)
}

func sidebarJSON(path string) (map[string]json.RawMessage, bool) {
	f, err := os.Open(path)
	if err != nil {
		return nil, false
	}
	defer f.Close()
	data, err := io.ReadAll(io.LimitReader(f, 16<<20))
	var fields map[string]json.RawMessage
	if err != nil || json.Unmarshal(data, &fields) != nil {
		return nil, false
	}
	return fields, true
}

func decodeSetting(raw json.RawMessage, dst any) bool {
	if len(raw) > 0 && raw[0] == '"' {
		var encoded string
		if json.Unmarshal(raw, &encoded) != nil {
			return false
		}
		raw = []byte(encoded)
	}
	return len(raw) > 0 && string(raw) != "null" && json.Unmarshal(raw, dst) == nil
}

func (idx *CodexIndex) Sidebar() (Sidebar, bool) {
	if idx == nil {
		return Sidebar{}, false
	}
	dir := filepath.Dir(idx.rootDir)
	settings := make(map[string]json.RawMessage)
	path := filepath.Join(dir, ".codex-global-state.sqlite")
	if _, err := os.Stat(path); os.IsNotExist(err) {
		// Legacy builds wrote JSON. Never override a live database with a stale export.
		settings, _ = sidebarJSON(filepath.Join(dir, ".codex-global-state.json"))
	} else if !sidebarDB(path, func(ctx context.Context, db *sql.DB) bool {
		rows, err := db.QueryContext(ctx, `SELECT key,value FROM settings WHERE key IN
			('local-projects','project-order','unified-sidebar-project-order-v1',
			 'sidebar-project-thread-orders','pinned-thread-ids','app-server-pinned-thread-order-v1')`)
		if err != nil {
			return false
		}
		defer rows.Close()
		for rows.Next() {
			var k string
			var v []byte
			if rows.Scan(&k, &v) != nil {
				return false
			}
			settings[k] = v
		}
		return rows.Err() == nil
	}) {
		return Sidebar{}, false
	}
	var projects map[string]struct {
		RootPaths []string `json:"rootPaths"`
	}
	if !decodeSetting(settings["local-projects"], &projects) {
		return Sidebar{}, false
	}
	var unified, regular []string
	hasUnified := decodeSetting(settings["unified-sidebar-project-order-v1"], &unified)
	if !decodeSetting(settings["project-order"], &regular) && !hasUnified {
		return Sidebar{}, false
	}
	ids := make([]string, 0, len(projects))
	for _, s := range unified {
		if id, ok := strings.CutPrefix(s, "codex:project:"); ok {
			ids = append(ids, id)
		}
	}
	ids = append(ids, regular...)
	order := Sidebar{Roots: map[string]int{}, Threads: map[string]int{}}
	seen := map[string]bool{}
	for i, id := range ids {
		if seen[id] {
			continue
		}
		seen[id] = true
		for _, dir := range projects[id].RootPaths {
			if !filepath.IsAbs(dir) {
				continue
			}
			if rank, ok := order.Roots[dir]; ok && rank != i {
				order.Roots[dir] = -1
			} else {
				order.Roots[dir] = i
			}
		}
	}
	var pinned []string
	if !decodeSetting(settings["app-server-pinned-thread-order-v1"], &pinned) {
		decodeSetting(settings["pinned-thread-ids"], &pinned)
	}
	for i, id := range pinned {
		order.Threads[id] = i
	}
	var threadLists map[string]struct {
		ThreadIDs []string `json:"threadIds"`
		SortKey   string   `json:"sortKey"`
	}
	if decodeSetting(settings["sidebar-project-thread-orders"], &threadLists) {
		for id, list := range threadLists {
			// A list cached for updated_at is quickly stale. Respect explicit manual orders only.
			if !seen[id] || (list.SortKey != "manual" && list.SortKey != "custom") {
				continue
			}
			for i, key := range list.ThreadIDs {
				if _, ok := order.Threads[key]; !ok {
					order.Threads[key] = len(pinned) + i
				}
			}
		}
	}
	return order, true
}

func AntigravitySidebar(brainDir, configDir string) (Sidebar, bool) {
	if brainDir == "" || configDir == "" {
		return Sidebar{}, false
	}
	state, ok := sidebarJSON(filepath.Join(configDir, "Antigravity", "app_storage.json"))
	var ids []string
	if !ok || !decodeSetting(state["projectsOrder"], &ids) {
		return Sidebar{}, false
	}
	ranks := make(map[string]int, len(ids))
	for i, id := range ids {
		if id != "" {
			ranks[id] = i
		}
	}
	order := Sidebar{Threads: map[string]int{}, Projects: map[string]int{}}
	ok = sidebarDB(filepath.Join(filepath.Dir(brainDir), "conversation_summaries.db"), func(ctx context.Context, db *sql.DB) bool {
		rows, err := db.QueryContext(ctx, `SELECT conversation_id,project_id,coalesce(pinned,0) FROM conversation_summaries WHERE nesting_depth=0 AND killed=0`)
		if err != nil {
			return false
		}
		defer rows.Close()
		for rows.Next() {
			var id string
			var project sql.NullString
			var pinned bool
			if rows.Scan(&id, &project, &pinned) != nil {
				return false
			}
			if rank, exists := ranks[project.String]; exists {
				order.Projects[id] = rank
			}
			if pinned {
				order.Threads[id] = 0
			}
		}
		return rows.Err() == nil
	})
	return order, ok
}
