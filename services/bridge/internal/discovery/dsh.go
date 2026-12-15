package discovery

import (
	"bufio"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/store"
	"github.com/klauspost/compress/zstd"
)

type dshMetaEntry struct {
	modTime time.Time
	size    int64
	summary SessionSummary
	skip    bool
}

// DshIndex discovers and loads DeepSeek Harness desktop/CLI sessions stored in
// ~/.dsh/sessions/<workspace>/<session-id>/session.v4.jsonl.zstd.
type DshIndex struct {
	root   string
	mu     sync.RWMutex
	byID   map[string]string
	cached map[string]dshMetaEntry
}

func DefaultDshSessionsDir() string {
	if custom := strings.TrimSpace(os.Getenv("DSH_HOME")); custom != "" {
		return filepath.Join(custom, "sessions")
	}
	home, err := os.UserHomeDir()
	if err != nil || home == "" {
		return ""
	}
	return filepath.Join(home, ".dsh", "sessions")
}

func NewDshIndex(root string) *DshIndex {
	if strings.TrimSpace(root) == "" {
		root = DefaultDshSessionsDir()
	}
	return &DshIndex{
		root:   root,
		byID:   make(map[string]string),
		cached: make(map[string]dshMetaEntry),
	}
}

func walkDshSessionFiles(dir string, out *[]string) {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return
	}
	for _, entry := range entries {
		full := filepath.Join(dir, entry.Name())
		if entry.IsDir() || entry.Type()&os.ModeSymlink != 0 {
			if info, statErr := os.Stat(full); statErr == nil && info.IsDir() {
				walkDshSessionFiles(full, out)
				continue
			}
		}
		if strings.EqualFold(entry.Name(), "session.v4.jsonl.zstd") {
			*out = append(*out, full)
		}
	}
}

func (idx *DshIndex) List(limit int) []SessionSummary {
	if idx == nil || idx.root == "" {
		return nil
	}
	if _, err := os.Stat(idx.root); err != nil {
		return nil
	}
	var files []string
	walkDshSessionFiles(idx.root, &files)

	out := make([]SessionSummary, 0, len(files))
	for _, p := range files {
		info, err := os.Stat(p)
		if err != nil || info.IsDir() {
			continue
		}
		idx.mu.RLock()
		prev, hasPrev := idx.cached[p]
		idx.mu.RUnlock()
		if hasPrev && prev.modTime.Equal(info.ModTime()) && prev.size == info.Size() {
			if !prev.skip {
				out = append(out, prev.summary)
			}
			continue
		}
		sum, skip, err := parseDshSummary(p, info.ModTime())
		if err != nil {
			continue
		}
		idx.mu.Lock()
		idx.cached[p] = dshMetaEntry{
			modTime: info.ModTime(),
			size:    info.Size(),
			summary: sum,
			skip:    skip,
		}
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

func (idx *DshIndex) Load(sessionID string) (*SessionDetail, error) {
	if idx == nil {
		return nil, fmt.Errorf("dsh index unavailable")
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
		return nil, fmt.Errorf("dsh session not found: %s", sessionID)
	}
	info, err := os.Stat(path)
	if err != nil {
		return nil, err
	}
	sum, msgs, _, err := parseDshFile(path, info.ModTime(), true)
	if err != nil {
		return nil, err
	}
	return &SessionDetail{
		SessionSummary: sum,
		Messages:       msgs,
	}, nil
}

func parseDshSummary(path string, modTime time.Time) (SessionSummary, bool, error) {
	sum, _, skip, err := parseDshFile(path, modTime, false)
	return sum, skip, err
}

func parseDshFile(path string, modTime time.Time, includeMsgs bool) (SessionSummary, []store.Message, bool, error) {
	f, err := os.Open(path)
	if err != nil {
		return SessionSummary{}, nil, false, err
	}
	defer f.Close()

	zr, err := zstd.NewReader(f)
	if err != nil {
		return SessionSummary{}, nil, false, err
	}
	defer zr.Close()

	var (
		sid         = filepath.Base(filepath.Dir(path))
		cwd         string
		title       string
		firstPrompt string
		model       string
		updatedAt   = modTime
		isSubagent  bool
		msgs        []store.Message
		msgIdx      int
	)
	br := bufio.NewReaderSize(zr, 64*1024)
	for {
		line, rerr := br.ReadBytes('\n')
		if len(line) > 0 {
			trimmed := strings.TrimSpace(string(line))
			if trimmed != "" {
				parseDshLine(trimmed, includeMsgs, &sid, &cwd, &title, &firstPrompt, &model, &updatedAt, &isSubagent, &msgs, &msgIdx)
				if isSubagent {
					return SessionSummary{}, nil, true, nil
				}
			}
		}
		if rerr != nil {
			if rerr == io.EOF {
				break
			}
			// Partial trailing frame shouldn't fail an otherwise readable session.
			break
		}
	}
	if title == "" {
		title = firstPrompt
	}
	if title == "" {
		title = "DeepSeek 会话"
	}
	proj := projectBaseName(cwd, "DeepSeek")
	sum := SessionSummary{
		ID:              "dsh_" + sid,
		ProviderID:      "dsh",
		ProjectName:     proj,
		Title:           trimRunes(title, 64),
		Workdir:         cwd,
		Model:           model,
		RemoteSessionID: sid,
		OriginForm:      "desktop",
		Source:          "dsh",
		UpdatedAt:       updatedAt,
	}
	return sum, msgs, false, nil
}

func parseDshLine(
	raw string,
	includeMsgs bool,
	sid, cwd, title, firstPrompt, model *string,
	updatedAt *time.Time,
	isSubagent *bool,
	msgs *[]store.Message,
	msgIdx *int,
) {
	var env struct {
		Type            string          `json:"type"`
		ID              string          `json:"id"`
		Cwd             string          `json:"cwd"`
		CreatedAt       int64           `json:"createdAt"`
		Time            int64           `json:"time"`
		DelegationDepth int             `json:"delegationDepth"`
		Data            json.RawMessage `json:"data"`
	}
	if json.Unmarshal([]byte(raw), &env) != nil {
		return
	}
	if env.Time > 0 {
		t := time.UnixMilli(env.Time)
		if t.After(*updatedAt) {
			*updatedAt = t
		}
	}
	switch env.Type {
	case "session":
		if env.DelegationDepth > 0 {
			*isSubagent = true
			return
		}
		if env.ID != "" {
			*sid = env.ID
		}
		if env.Cwd != "" {
			*cwd = env.Cwd
		}
		if env.CreatedAt > 0 {
			t := time.UnixMilli(env.CreatedAt)
			if t.After(*updatedAt) {
				*updatedAt = t
			}
		}
	case "session/title":
		var d struct {
			Title string `json:"title"`
		}
		if json.Unmarshal(env.Data, &d) == nil && strings.TrimSpace(d.Title) != "" {
			*title = strings.TrimSpace(d.Title)
		}
	case "model/selection":
		var d struct {
			Model           string `json:"model"`
			ReasoningEffort string `json:"reasoningEffort"`
		}
		if json.Unmarshal(env.Data, &d) == nil && strings.TrimSpace(d.Model) != "" {
			*model = strings.TrimSpace(d.Model)
		}
	case "user/message":
		var d struct {
			ID      string `json:"id"`
			Content []struct {
				Type string `json:"type"`
				Text string `json:"text"`
			} `json:"content"`
			Source struct {
				Kind string `json:"kind"`
			} `json:"source"`
		}
		if json.Unmarshal(env.Data, &d) != nil {
			return
		}
		if d.Source.Kind == "user-approval" || d.Source.Kind == "system" {
			return
		}
		text := joinDshTextParts(d.Content)
		if text == "" {
			return
		}
		if *firstPrompt == "" {
			*firstPrompt = strings.Split(text, "\n")[0]
		}
		if includeMsgs {
			*msgIdx++
			ts := *updatedAt
			if env.Time > 0 {
				ts = time.UnixMilli(env.Time)
			}
			id := d.ID
			if id == "" {
				id = fmt.Sprintf("dsh_u_%d", *msgIdx)
			}
			*msgs = append(*msgs, store.Message{ID: id, Role: "user", Content: text, CreatedAt: ts})
		}
	case "assistant/message":
		if !includeMsgs {
			return
		}
		var d struct {
			Message struct {
				Content []struct {
					Type string `json:"type"`
					Text string `json:"text"`
				} `json:"content"`
			} `json:"message"`
		}
		if json.Unmarshal(env.Data, &d) != nil {
			return
		}
		text := joinDshTextParts(d.Message.Content)
		if text == "" {
			return
		}
		*msgIdx++
		ts := *updatedAt
		if env.Time > 0 {
			ts = time.UnixMilli(env.Time)
		}
		*msgs = append(*msgs, store.Message{
			ID:        fmt.Sprintf("dsh_a_%d", *msgIdx),
			Role:      "assistant",
			Content:   text,
			CreatedAt: ts,
		})
	}
}

func joinDshTextParts(parts []struct {
	Type string `json:"type"`
	Text string `json:"text"`
}) string {
	var sb strings.Builder
	for _, p := range parts {
		if p.Type != "text" && p.Type != "output_text" && p.Type != "" {
			continue
		}
		t := strings.TrimSpace(p.Text)
		if t == "" {
			continue
		}
		if sb.Len() > 0 {
			sb.WriteString("\n")
		}
		sb.WriteString(t)
	}
	return strings.TrimSpace(sb.String())
}

func projectBaseName(cwd, fallback string) string {
	norm := strings.TrimRight(strings.ReplaceAll(strings.TrimSpace(cwd), "\\", "/"), "/")
	if norm == "" {
		return fallback
	}
	base := path.Base(norm)
	if base == "" || base == "." || base == "/" {
		return fallback
	}
	return base
}

func trimRunes(s string, max int) string {
	s = strings.TrimSpace(strings.ReplaceAll(strings.ReplaceAll(s, "\r", " "), "\n", " "))
	r := []rune(s)
	if len(r) <= max {
		return s
	}
	return string(r[:max]) + "..."
}
