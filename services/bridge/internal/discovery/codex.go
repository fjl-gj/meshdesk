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
	scanMax := len(files)
	if limit > 0 && scanMax > limit*4 {
		scanMax = limit * 4
	}
	indexNames := loadCodexIndexNames(filepath.Dir(c.rootDir))

	out := make([]SessionSummary, 0, min(limit, scanMax))
	c.mu.Lock()
	for _, f := range files[:scanMax] {
		id, cwd, title, model := peekCodexHeader(f.path)
		if id == "" {
			continue
		}
		if idxName, ok := indexNames[id]; ok {
			if strings.EqualFold(idxName, "Guardian review") {
				continue
			}
			if idxName != "" {
				title = cleanText(idxName)
			}
		}
		if title == "" {
			continue
		}
		c.byID[id] = f.path
		out = append(out, SessionSummary{
			ID:              "cdx_" + id,
			ProviderID:      "codex",
			ProjectName:     projectNameFromPath(cwd),
			Title:           title,
			Workdir:         cwd,
			Model:           model,
			RemoteSessionID: id,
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
	cwd, title, model, msgs := parseCodexSession(path)
	if idxName := loadCodexIndexNames(filepath.Dir(c.rootDir))[rawID]; idxName != "" && !strings.EqualFold(idxName, "Guardian review") {
		title = cleanText(idxName)
	}
	if title == "" {
		title = "Codex " + rawID[:min(8, len(rawID))]
	}
	return &SessionDetail{
		SessionSummary: SessionSummary{
			ID:              "cdx_" + rawID,
			ProviderID:      "codex",
			ProjectName:     projectNameFromPath(cwd),
			Title:           title,
			Workdir:         cwd,
			Model:           model,
			RemoteSessionID: rawID,
			Source:          "local",
			UpdatedAt:       info.ModTime(),
		},
		Messages: msgs,
	}, nil
}

func loadCodexIndexNames(codexHome string) map[string]string {
	out := make(map[string]string)
	f, err := os.Open(filepath.Join(codexHome, "session_index.jsonl"))
	if err != nil {
		return out
	}
	defer f.Close()
	sc := bufio.NewScanner(f)
	sc.Buffer(make([]byte, 0, 64*1024), 2*1024*1024)
	for sc.Scan() {
		var row struct {
			ID         string `json:"id"`
			ThreadName string `json:"thread_name"`
		}
		if json.Unmarshal(sc.Bytes(), &row) == nil && row.ID != "" {
			out[row.ID] = strings.TrimSpace(row.ThreadName)
		}
	}
	return out
}

func peekCodexHeader(path string) (id, cwd, title, model string) {
	f, err := os.Open(path)
	if err != nil {
		return "", "", "", ""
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
		switch row.Type {
		case "session_meta":
			if id == "" {
				var meta struct {
					ID  string `json:"id"`
					CWD string `json:"cwd"`
				}
				if json.Unmarshal(row.Payload, &meta) == nil {
					id, cwd = meta.ID, meta.CWD
				}
			}
		case "turn_context":
			var tc struct {
				Model string `json:"model"`
				CWD   string `json:"cwd"`
			}
			if json.Unmarshal(row.Payload, &tc) == nil {
				if tc.Model != "" {
					model = tc.Model
				}
				if cwd == "" && tc.CWD != "" {
					cwd = tc.CWD
				}
			}
		case "response_item":
			if title == "" {
				if role, txt := extractCodexMsg(row.Payload); role == "user" && txt != "" {
					title = truncateTitle(txt, 36)
				}
			}
		}
		if id != "" && title != "" && model != "" {
			break
		}
	}
	return id, cwd, title, model
}

func parseCodexSession(path string) (cwd, title, model string, msgs []store.Message) {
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
		} else if row.Type == "turn_context" {
			var tc struct{ Model string `json:"model"` }
			if json.Unmarshal(row.Payload, &tc) == nil && tc.Model != "" {
				model = tc.Model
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
	return cwd, title, model, msgs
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
		sb.WriteString(cleanText(t))
	}
	return item.Role, strings.TrimSpace(sb.String())
}
