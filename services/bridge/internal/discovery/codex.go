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

	"github.com/chrisfang/antigravity-remote-bridge/internal/store"
)

type CodexIndex struct {
	mu      sync.RWMutex
	rootDir string
	byID    map[string]string
}

func NewCodexIndex(rootDir string) *CodexIndex {
	if rootDir == "" {
		home, _ := os.UserHomeDir()
		rootDir = filepath.Join(home, ".codex", "sessions")
	}
	return &CodexIndex{rootDir: rootDir, byID: make(map[string]string)}
}

func (c *CodexIndex) List(limit int) []SessionSummary {
	type fitem struct {
		path  string
		mtime time.Time
	}
	var files []fitem
	_ = filepath.WalkDir(c.rootDir, func(path string, d os.DirEntry, err error) error {
		if err != nil || d.IsDir() || !strings.HasSuffix(d.Name(), ".jsonl") {
			return nil
		}
		if info, err := d.Info(); err == nil {
			files = append(files, fitem{path: path, mtime: info.ModTime()})
		}
		return nil
	})
	sort.Slice(files, func(i, j int) bool { return files[i].mtime.After(files[j].mtime) })
	if limit > 0 && len(files) > limit {
		files = files[:limit]
	}

	out := make([]SessionSummary, 0, len(files))
	c.mu.Lock()
	for _, f := range files {
		id, cwd, title := peekCodexHeader(f.path)
		if id == "" {
			continue
		}
		c.byID[id] = f.path
		if title == "" {
			title = "Codex " + id[:min(8, len(id))]
		}
		out = append(out, SessionSummary{
			ID:              "cdx_" + id,
			ProviderID:      "codex",
			Title:           title,
			Workdir:         cwd,
			RemoteSessionID: id,
			Source:          "local",
			UpdatedAt:       f.mtime,
		})
	}
	c.mu.Unlock()
	return out
}

func (c *CodexIndex) Load(rawID string) (*SessionDetail, error) {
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
		return nil, errors.New("codex session not found")
	}
	info, err := os.Stat(path)
	if err != nil {
		return nil, err
	}
	cwd, title, msgs := parseCodexSession(path)
	if title == "" {
		title = "Codex " + rawID[:min(8, len(rawID))]
	}
	return &SessionDetail{
		SessionSummary: SessionSummary{
			ID:              "cdx_" + rawID,
			ProviderID:      "codex",
			Title:           title,
			Workdir:         cwd,
			RemoteSessionID: rawID,
			Source:          "local",
			UpdatedAt:       info.ModTime(),
		},
		Messages: msgs,
	}, nil
}

func peekCodexHeader(path string) (id, cwd, title string) {
	f, err := os.Open(path)
	if err != nil {
		return "", "", ""
	}
	defer f.Close()
	sc := bufio.NewScanner(f)
	sc.Buffer(make([]byte, 0, 64*1024), 4*1024*1024)
	for i := 0; i < 60 && sc.Scan(); i++ {
		var row struct {
			Type    string          `json:"type"`
			Payload json.RawMessage `json:"payload"`
		}
		if json.Unmarshal(sc.Bytes(), &row) != nil {
			continue
		}
		if row.Type == "session_meta" && id == "" {
			var meta struct {
				ID  string `json:"id"`
				CWD string `json:"cwd"`
			}
			if json.Unmarshal(row.Payload, &meta) == nil {
				id, cwd = meta.ID, meta.CWD
			}
		} else if row.Type == "response_item" && title == "" {
			if role, txt := extractCodexMsg(row.Payload); role == "user" && txt != "" {
				title = truncateTitle(txt, 36)
			}
		}
		if id != "" && title != "" {
			break
		}
	}
	return id, cwd, title
}

func parseCodexSession(path string) (cwd, title string, msgs []store.Message) {
	f, err := os.Open(path)
	if err != nil {
		return "", "", nil
	}
	defer f.Close()
	sc := bufio.NewScanner(f)
	sc.Buffer(make([]byte, 0, 64*1024), 8*1024*1024)
	idx := 0
	for sc.Scan() {
		var row struct {
			Type      string          `json:"type"`
			Timestamp string          `json:"timestamp"`
			Payload   json.RawMessage `json:"payload"`
		}
		if json.Unmarshal(sc.Bytes(), &row) != nil {
			continue
		}
		if row.Type == "session_meta" && cwd == "" {
			var meta struct{ CWD string `json:"cwd"` }
			if json.Unmarshal(row.Payload, &meta) == nil {
				cwd = meta.CWD
			}
		} else if row.Type == "response_item" {
			role, txt := extractCodexMsg(row.Payload)
			if txt == "" {
				continue
			}
			if role == "user" && title == "" {
				title = truncateTitle(txt, 36)
			}
			ts, _ := time.Parse(time.RFC3339, row.Timestamp)
			if ts.IsZero() {
				ts = time.Now()
			}
			idx++
			msgs = append(msgs, store.Message{
				ID:        fmt.Sprintf("cm_%d", idx),
				Role:      role,
				Content:   txt,
				CreatedAt: ts,
			})
		}
	}
	return cwd, title, msgs
}

func extractCodexMsg(raw json.RawMessage) (string, string) {
	var item struct {
		Type    string `json:"type"`
		Role    string `json:"role"`
		Content []struct {
			Text string `json:"text"`
		} `json:"content"`
	}
	if json.Unmarshal(raw, &item) != nil || item.Type != "message" {
		return "", ""
	}
	if item.Role != "user" && item.Role != "assistant" {
		return "", ""
	}
	var sb strings.Builder
	for _, c := range item.Content {
		t := strings.TrimSpace(c.Text)
		if t == "" || strings.HasPrefix(t, "# AGENTS.md") || strings.HasPrefix(t, "<environment_context>") || strings.HasPrefix(t, "<INSTRUCTIONS>") {
			continue
		}
		if sb.Len() > 0 {
			sb.WriteString("\n")
		}
		sb.WriteString(t)
	}
	return item.Role, strings.TrimSpace(sb.String())
}
