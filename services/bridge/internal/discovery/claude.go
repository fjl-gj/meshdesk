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
	walkJSONLFiles(c.rootDir, 6, false, func(path string, info os.FileInfo) {
		if strings.HasPrefix(filepath.Base(path), "agent-") || info.Size() == 0 {
			return
		}
		files = append(files, fitem{path: path, mtime: info.ModTime(), size: info.Size()})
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
			OriginForm:      "cli",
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
			OriginForm:      "cli",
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
		if m := sanitizeClaudeModel(row.Message.Model); m != "" {
			model = m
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
	var (
		pendingThought strings.Builder
		pendingTools   []store.ToolStep
	)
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
		if m := sanitizeClaudeModel(row.Message.Model); m != "" {
			model = m
		}
		if row.Type != "user" && row.Type != "assistant" {
			continue
		}
		txt, thought, tools := extractClaudeBlocks(row.Message.Content)
		if row.Type == "assistant" {
			if thought != "" && pendingThought.Len() < 4096 {
				if pendingThought.Len() > 0 {
					pendingThought.WriteString("\n")
				}
				pendingThought.WriteString(thought)
			}
			for _, st := range tools {
				if len(pendingTools) < 24 {
					pendingTools = append(pendingTools, st)
				}
			}
		} else {
			pendingThought.Reset()
			pendingTools = nil
		}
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
		msg := store.Message{
			ID:        fmt.Sprintf("cl_%d", idx),
			Role:      row.Type,
			Content:   txt,
			CreatedAt: ts,
		}
		if row.Type == "assistant" {
			msg.Thought = trimTraceRunes(strings.TrimSpace(pendingThought.String()), 2400)
			if len(pendingTools) > 0 {
				msg.ToolSteps = append([]store.ToolStep(nil), pendingTools...)
			}
			pendingThought.Reset()
			pendingTools = nil
		}
		msgs = append(msgs, msg)
	}
	return cwd, title, model, msgs
}

func extractClaudeContent(raw json.RawMessage) string {
	txt, _, _ := extractClaudeBlocks(raw)
	return txt
}

func extractClaudeBlocks(raw json.RawMessage) (string, string, []store.ToolStep) {
	if len(raw) == 0 {
		return "", "", nil
	}
	var s string
	if json.Unmarshal(raw, &s) == nil {
		return cleanText(s), "", nil
	}
	var blocks []struct {
		Type     string          `json:"type"`
		Text     string          `json:"text"`
		Thinking string          `json:"thinking"`
		Name     string          `json:"name"`
		Input    json.RawMessage `json:"input"`
	}
	if json.Unmarshal(raw, &blocks) != nil {
		return "", "", nil
	}
	var textParts, thoughtParts []string
	var steps []store.ToolStep
	for _, b := range blocks {
		switch b.Type {
		case "text":
			if t := strings.TrimSpace(b.Text); t != "" {
				textParts = append(textParts, t)
			}
		case "thinking":
			th := strings.TrimSpace(b.Thinking)
			if th == "" {
				th = strings.TrimSpace(b.Text)
			}
			if th != "" {
				thoughtParts = append(thoughtParts, th)
			}
		case "tool_use":
			name := strings.TrimSpace(b.Name)
			if name == "" {
				name = "tool"
			}
			steps = append(steps, store.ToolStep{
				ToolName: trimTraceRunes(name, 80),
				Summary:  summarizeToolArgs(string(b.Input)),
			})
		}
	}
	return cleanText(strings.Join(textParts, "\n")), strings.Join(thoughtParts, "\n"), steps
}

func trimTraceRunes(s string, max int) string {
	r := []rune(s)
	if len(r) <= max {
		return s
	}
	return string(r[:max]) + "…"
}

func summarizeToolArgs(raw string) string {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return ""
	}
	var m map[string]any
	if json.Unmarshal([]byte(raw), &m) == nil {
		for _, k := range []string{"command", "cmd", "file_path", "path", "pattern", "query", "url"} {
			if v, ok := m[k]; ok {
				if sv := strings.TrimSpace(fmt.Sprint(v)); sv != "" {
					if nl := strings.IndexByte(sv, '\n'); nl >= 0 {
						sv = strings.TrimSpace(sv[:nl])
					}
					return trimTraceRunes(sv, 160)
				}
			}
		}
	}
	if nl := strings.IndexByte(raw, '\n'); nl >= 0 {
		raw = strings.TrimSpace(raw[:nl])
	}
	return trimTraceRunes(raw, 140)
}

func sanitizeClaudeModel(raw string) string {
	m := strings.TrimSpace(raw)
	if m == "" {
		return ""
	}
	// Claude Code emits internal placeholder model names such as "<synthetic>"
	// for unauthenticated/error turns; hide those from session lists.
	if strings.HasPrefix(m, "<") && strings.HasSuffix(m, ">") {
		return ""
	}
	return m
}
