package discovery

import (
	"bufio"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/store"
)

type claudeHeaderCache struct {
	mtime time.Time
	size  int64
	id    string
	cwd   string
	title string
	model string
}

type ClaudeIndex struct {
	mu      sync.RWMutex
	rootDir string
	byID    map[string]string
	headers map[string]claudeHeaderCache
}

func NewClaudeIndex(rootDir string) *ClaudeIndex {
	if rootDir == "" {
		home, _ := os.UserHomeDir()
		rootDir = filepath.Join(home, ".claude", "projects")
	}
	return &ClaudeIndex{
		rootDir: rootDir,
		byID:    make(map[string]string),
		headers: make(map[string]claudeHeaderCache),
	}
}

func (c *ClaudeIndex) List(limit int) []SessionSummary {
	type fitem struct {
		path  string
		mtime time.Time
		size  int64
	}
	var files []fitem
	_ = filepath.WalkDir(c.rootDir, func(path string, d os.DirEntry, err error) error {
		if err != nil || d.IsDir() || !strings.HasSuffix(d.Name(), ".jsonl") {
			return nil
		}
		if strings.HasPrefix(d.Name(), "agent-") {
			return nil
		}
		if info, err := d.Info(); err == nil && info.Size() > 0 {
			files = append(files, fitem{path: path, mtime: info.ModTime(), size: info.Size()})
		}
		return nil
	})
	sort.Slice(files, func(i, j int) bool { return files[i].mtime.After(files[j].mtime) })
	scanMax := len(files)
	if limit > 0 && scanMax > limit*3 {
		scanMax = limit * 3
	}

	out := make([]SessionSummary, 0, min(limit, scanMax))
	c.mu.Lock()
	for _, f := range files[:scanMax] {
		hc, ok := c.headers[f.path]
		if !ok || !hc.mtime.Equal(f.mtime) || hc.size != f.size {
			id, cwd, title, model := peekClaudeHeader(f.path)
			hc = claudeHeaderCache{mtime: f.mtime, size: f.size, id: id, cwd: cwd, title: title, model: model}
			c.headers[f.path] = hc
		}
		if hc.id == "" || hc.title == "" {
			continue
		}
		c.byID[hc.id] = f.path
		out = append(out, SessionSummary{
			ID:              "cld_" + hc.id,
			ProviderID:      "claude",
			ProjectName:     projectNameFromPath(hc.cwd),
			Title:           hc.title,
			Workdir:         hc.cwd,
			Model:           hc.model,
			Running:         time.Since(f.mtime) < 20*time.Second,
			RemoteSessionID: hc.id,
			Source:          "local",
			UpdatedAt:       f.mtime,
		})
		if limit > 0 && len(out) >= limit {
			break
		}
	}
	c.mu.Unlock()
	return out
}

func (c *ClaudeIndex) Load(rawID string) (*SessionDetail, error) {
	c.mu.RLock()
	path := c.byID[rawID]
	c.mu.RUnlock()
	if path == "" {
		c.List(80)
		c.mu.RLock()
		path = c.byID[rawID]
		c.mu.RUnlock()
	}
	if path == "" {
		return nil, errors.New("claude session not found")
	}
	info, err := os.Stat(path)
	if err != nil {
		return nil, err
	}
	cwd, title, model, msgs := parseClaudeSession(path)
	if title == "" {
		title = "Claude " + rawID[:min(8, len(rawID))]
	}
	return &SessionDetail{
		SessionSummary: SessionSummary{
			ID:              "cld_" + rawID,
			ProviderID:      "claude",
			ProjectName:     projectNameFromPath(cwd),
			Title:           title,
			Workdir:         cwd,
			Model:           model,
			Running:         time.Since(info.ModTime()) < 20*time.Second,
			RemoteSessionID: rawID,
			Source:          "local",
			UpdatedAt:       info.ModTime(),
		},
		Messages: msgs,
	}, nil
}

func peekClaudeHeader(path string) (id, cwd, title, model string) {
	f, err := os.Open(path)
	if err != nil {
		return "", "", "", ""
	}
	defer f.Close()
	id = strings.TrimSuffix(filepath.Base(path), ".jsonl")
	sc := bufio.NewScanner(f)
	sc.Buffer(make([]byte, 0, 64*1024), 4*1024*1024)
	for i := 0; i < 60 && sc.Scan(); i++ {
		var row struct {
			Type      string `json:"type"`
			SessionID string `json:"sessionId"`
			CWD       string `json:"cwd"`
			Message   struct {
				Model   string          `json:"model"`
				Content json.RawMessage `json:"content"`
			} `json:"message"`
		}
		if json.Unmarshal(sc.Bytes(), &row) != nil {
			continue
		}
		if row.SessionID != "" {
			id = row.SessionID
		}
		if cwd == "" && row.CWD != "" {
			cwd = row.CWD
		}
		if row.Message.Model != "" {
			model = row.Message.Model
		}
		if title == "" && row.Type == "user" {
			if txt := extractClaudeContent(row.Message.Content); txt != "" {
				title = truncateTitle(txt, 36)
			}
		}
		if id != "" && cwd != "" && title != "" && model != "" {
			break
		}
	}
	return id, cwd, title, model
}

func parseClaudeSession(path string) (cwd, title, model string, msgs []store.Message) {
	f, err := os.Open(path)
	if err != nil {
		return "", "", "", nil
	}
	defer f.Close()
	sc := bufio.NewScanner(f)
	sc.Buffer(make([]byte, 0, 64*1024), 8*1024*1024)
	idx := 0
	for sc.Scan() {
		var row struct {
			Type      string `json:"type"`
			CWD       string `json:"cwd"`
			Timestamp string `json:"timestamp"`
			Message   struct {
				Model   string          `json:"model"`
				Content json.RawMessage `json:"content"`
			} `json:"message"`
		}
		if json.Unmarshal(sc.Bytes(), &row) != nil {
			continue
		}
		if cwd == "" && row.CWD != "" {
			cwd = row.CWD
		}
		if row.Message.Model != "" {
			model = row.Message.Model
		}
		if row.Type != "user" && row.Type != "assistant" {
			continue
		}
		txt := extractClaudeContent(row.Message.Content)
		if txt == "" {
			continue
		}
		if row.Type == "user" && title == "" {
			title = truncateTitle(txt, 36)
		}
		ts, _ := time.Parse(time.RFC3339, row.Timestamp)
		if ts.IsZero() {
			ts = time.Now()
		}
		idx++
		msgs = append(msgs, store.Message{
			ID:        fmt.Sprintf("cl_%d", idx),
			Role:      row.Type,
			Content:   txt,
			CreatedAt: ts,
		})
	}
	return cwd, title, model, msgs
}

func extractClaudeContent(raw json.RawMessage) string {
	if len(raw) == 0 {
		return ""
	}
	var s string
	if json.Unmarshal(raw, &s) == nil {
		return cleanText(s)
	}
	var blocks []struct {
		Type string `json:"type"`
		Text string `json:"text"`
	}
	if json.Unmarshal(raw, &blocks) == nil {
		var parts []string
		for _, b := range blocks {
			if b.Type == "text" && strings.TrimSpace(b.Text) != "" {
				parts = append(parts, strings.TrimSpace(b.Text))
			}
		}
		return cleanText(strings.Join(parts, "\n"))
	}
	return ""
}
