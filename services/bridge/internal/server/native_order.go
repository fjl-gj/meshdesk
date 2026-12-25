package server

import (
	"os"
	"sort"
	"strings"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/discovery"
)

type nativeOrderCache struct {
	checked    time.Time
	codex, agy discovery.Sidebar
}

// Called from the serialized catalog scan. Keep the last good reading on transient
// database errors. Ordering is optional and never participates in session identity.
func (s *Server) applyNativeOrder(rows []discovery.SessionSummary) {
	c := &s.sidebars
	if time.Since(c.checked) > 10*time.Second {
		c.checked = time.Now()
		if order, ok := s.codexIdx.Sidebar(); ok {
			c.codex = order
		}
		config, _ := os.UserConfigDir()
		if order, ok := discovery.AntigravitySidebar(s.brainDir, config); ok {
			c.agy = order
		}
	}
	c.assign(rows)
}

// Replace absolute sidebar positions with relative positions on a per-request
// copy. A gap in a native sidebar must not disclose the number of hidden rows.
func compactNativeRanks(rows []discovery.SessionSummary) {
	type group struct {
		provider, path string
		thread         bool
	}
	fields := make(map[group][]**int)
	for i := range rows {
		r := &rows[i]
		if r.ProjectOrder != nil {
			g := group{provider: r.ProviderID}
			fields[g] = append(fields[g], &r.ProjectOrder)
		}
		if r.ThreadOrder != nil {
			g := group{provider: r.ProviderID, path: r.Workdir, thread: true}
			fields[g] = append(fields[g], &r.ThreadOrder)
		}
	}
	for _, positions := range fields {
		sort.Slice(positions, func(i, j int) bool { return **positions[i] < **positions[j] })
		last, next := -1, -1
		for _, target := range positions {
			if **target != last {
				last = **target
				next++
			}
			n := next
			*target = &n
		}
	}
}

func (c *nativeOrderCache) assign(rows []discovery.SessionSummary) {
	codex, agy := map[string]int{}, map[string]int{}
	add := func(m map[string]int, path string, n int) {
		if path == "" {
			return
		}
		key := pathKey(path)
		if old, found := m[key]; found && old != n {
			n = -1
		}
		m[key] = n
	}
	for path, rank := range c.codex.Roots {
		add(codex, strings.TrimPrefix(path, `\\?\`), rank)
	}
	// The native summary DB can contain mirrored CLI rows all pointing to
	// one synthetic project. Only desktop records may establish directory order.
	for _, r := range rows {
		if r.ProviderID == "antigravity" && r.OriginForm == "desktop" {
			if n, ok := c.agy.Projects[r.RemoteSessionID]; ok {
				add(agy, r.Workdir, n)
			}
		}
	}
	for i := range rows {
		r := &rows[i]
		r.ProjectOrder, r.ThreadOrder = nil, nil
		var dirs, threads map[string]int
		switch r.ProviderID {
		case "antigravity":
			dirs = agy
			if r.OriginForm == "desktop" {
				threads = c.agy.Threads
			}
		case "codex":
			dirs, threads = codex, c.codex.Threads
		default:
			continue
		}
		if n, ok := dirs[pathKey(r.Workdir)]; ok && n >= 0 {
			r.ProjectOrder = &n
		}
		if n, ok := threads[r.RemoteSessionID]; ok && r.RemoteSessionID != "" {
			r.ThreadOrder = &n
		}
	}
}
