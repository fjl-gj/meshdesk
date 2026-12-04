package discovery

import (
	"bufio"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/store"
)

var wbSysReminderRe = regexp.MustCompile(`(?s)<system-reminder[^>]*>.*?</system-reminder>`)

type wbMetaEntry struct {
	modTime time.Time
	size    int64
	summary SessionSummary
	skip    bool
}

// WorkBuddyIndex discovers and loads Tencent WorkBuddy sessions stored in
// ~/.workbuddy/projects/<project-slug>/<session-uuid>.jsonl.
type WorkBuddyIndex struct {
	root   string
	mu     sync.RWMutex
	byID   map[string]string
	cached map[string]wbMetaEntry
}

func DefaultWorkBuddyProjectsDir() string {
	home, err := os.UserHomeDir()
	if err != nil || home == "" {
		return ""
	}
	return filepath.Join(home, ".workbuddy", "projects")
}

func NewWorkBuddyIndex(root string) *WorkBuddyIndex {
	if strings.TrimSpace(root) == "" {
		root = DefaultWorkBuddyProjectsDir()
	}
	return &WorkBuddyIndex{
		root:   root,
		byID:   make(map[string]string),
		cached: make(map[string]wbMetaEntry),
	}
}

func walkWorkBuddyJSONL(dir string, out *[]string) {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return
	}
	for _, entry := range entries {
		full := filepath.Join(dir, entry.Name())
		if entry.IsDir() || entry.Type()&os.ModeSymlink != 0 {
			if info, statErr := os.Stat(full); statErr == nil && info.IsDir() {
				walkWorkBuddyJSONL(full, out)
				continue
			}
		}
		lower := strings.ToLower(entry.Name())
		if strings.HasSuffix(lower, ".jsonl") {
			*out = append(*out, full)
		}
	}
}

func (idx *WorkBuddyIndex) List(limit int) []SessionSummary {
	if idx == nil || idx.root == "" {
		return nil
	}
	if _, err := os.Stat(idx.root); err != nil {
		return nil
	}
	var files []string
	walkWorkBuddyJSONL(idx.root, &files)

	out := make([]SessionSummary, 0, len(files))
	for _, p := range files {
		info, err := os.Stat(p)
		if err != nil || info.IsDir() || info.Size() == 0 {
			continue
		}
		idx.mu.RLock()
		prev, ok := idx.cached[p]
		idx.mu.RUnlock()
		if ok && prev.modTime.Equal(info.ModTime()) && prev.size == info.Size() {
			if !prev.skip {
				out = append(out, prev.summary)
			}
			continue
		}
		sum, _, skip, err := parseWorkBuddyFile(p, info.ModTime(), false)
		if err != nil {
			continue
		}
		idx.mu.Lock()
		idx.cached[p] = wbMetaEntry{modTime: info.ModTime(), size: info.Size(), summary: sum, skip: skip}
		if !skip && sum.RemoteSessionID != "" {
			idx.byID[sum.RemoteSessionID] = p
		}
		idx.mu.Unlock()
		if !skip {
			out = append(out, sum)
		}
	}
	sort.Slice(out, func(i, j int) bool { return out[i].UpdatedAt.After(out[j].UpdatedAt) })
	if limit > 0 && len(out) > limit {
		out = out[:limit]
	}
	return out
}

func (idx *WorkBuddyIndex) Load(sessionID string) (*SessionDetail, error) {
	if idx == nil {
		return nil, fmt.Errorf("workbuddy index unavailable")
	}
	idx.mu.RLock()
	path := idx.byID[sessionID]
	idx.mu.RUnlock()
	if path == "" {
		_ = idx.List(0)
		idx.mu.RLock()
		path = idx.byID[sessionID]
		idx.mu.RUnlock()
	}
	if path == "" {
		return nil, fmt.Errorf("workbuddy session not found: %s", sessionID)
	}
	info, err := os.Stat(path)
	if err != nil {
		return nil, err
	}
	sum, msgs, _, err := parseWorkBuddyFile(path, info.ModTime(), true)
	if err != nil {
		return nil, err
	}
	return &SessionDetail{SessionSummary: sum, Messages: msgs}, nil
}

func parseWorkBuddyFile(path string, modTime time.Time, includeMsgs bool) (SessionSummary, []store.Message, bool, error) {
	f, err := os.Open(path)
	if err != nil {
		return SessionSummary{}, nil, false, err
	}
	defer f.Close()

	sid := strings.TrimSuffix(filepath.Base(path), filepath.Ext(path))
	var (
		cwd         string
		title       string
		firstPrompt string
		model       string
		updatedAt   = modTime
		msgs        []store.Message
		msgIdx      int
	)
	br := bufio.NewReaderSize(f, 64*1024)
	for {
		line, rerr := br.ReadBytes('\n')
		if len(line) > 0 {
			var rec struct {
				Type         string `json:"type"`
				ID           string `json:"id"`
				SessionID    string `json:"sessionId"`
				Timestamp    int64  `json:"timestamp"`
				Cwd          string `json:"cwd"`
				AITitle      string `json:"aiTitle"`
				Role         string `json:"role"`
				ProviderData struct {
					Model string `json:"model"`
				} `json:"providerData"`
				Content json.RawMessage `json:"content"`
			}
			if json.Unmarshal(line, &rec) == nil {
				if rec.SessionID != "" {
					sid = rec.SessionID
				}
				if rec.Cwd != "" {
					cwd = rec.Cwd
				}
				if rec.Timestamp > 0 {
					if t := time.UnixMilli(rec.Timestamp); t.After(updatedAt) {
						updatedAt = t
					}
				}
				switch rec.Type {
				case "ai-title":
					if t := strings.TrimSpace(rec.AITitle); t != "" {
						title = t
					}
				case "reasoning":
					if m := strings.TrimSpace(rec.ProviderData.Model); m != "" {
						model = m
					}
				case "message":
					role := strings.ToLower(strings.TrimSpace(rec.Role))
					if role != "user" && role != "assistant" {
						break
					}
					txt := extractWorkBuddyText(rec.Content)
					if txt == "" {
						break
					}
					if role == "user" && firstPrompt == "" {
						firstPrompt = strings.Split(txt, "\n")[0]
					}
					if includeMsgs {
						msgIdx++
						ts := updatedAt
						if rec.Timestamp > 0 {
							ts = time.UnixMilli(rec.Timestamp)
						}
						id := rec.ID
						if id == "" {
							id = fmt.Sprintf("wb_%s_%d", role, msgIdx)
						}
						msgs = append(msgs, store.Message{ID: id, Role: role, Content: txt, CreatedAt: ts})
					}
				}
			}
		}
		if rerr != nil {
			break
		}
	}
	if title == "" {
		title = firstPrompt
	}
	if title == "" {
		return SessionSummary{}, nil, true, nil
	}
	proj := filepath.Base(strings.TrimRight(cwd, `/\`))
	if proj == "" || proj == "." {
		proj = "WorkBuddy"
	}
	return SessionSummary{
		ID:              "wb_" + sid,
		ProviderID:      "workbuddy",
		ProjectName:     proj,
		Title:           trimRunes(title, 64),
		Workdir:         cwd,
		Model:           model,
		RemoteSessionID: sid,
		Source:          "workbuddy",
		UpdatedAt:       updatedAt,
	}, msgs, false, nil
}

func extractWorkBuddyText(raw json.RawMessage) string {
	var parts []struct {
		Type string `json:"type"`
		Text string `json:"text"`
	}
	if json.Unmarshal(raw, &parts) == nil {
		var sb strings.Builder
		for _, p := range parts {
			if p.Type != "" && p.Type != "text" && p.Type != "input_text" && p.Type != "output_text" {
				continue
			}
			clean := strings.TrimSpace(wbSysReminderRe.ReplaceAllString(p.Text, ""))
			if clean == "" {
				continue
			}
			if sb.Len() > 0 {
				sb.WriteString("\n")
			}
			sb.WriteString(clean)
		}
		return strings.TrimSpace(sb.String())
	}
	var s string
	if json.Unmarshal(raw, &s) == nil {
		return strings.TrimSpace(wbSysReminderRe.ReplaceAllString(s, ""))
	}
	return ""
}
