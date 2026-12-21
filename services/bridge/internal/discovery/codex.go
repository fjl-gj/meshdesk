package discovery

import (
	"bufio"
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/store"
	"github.com/klauspost/compress/zstd"
)

type codexHeaderCache struct {
	mtime      time.Time
	updatedAt  time.Time
	size       int64
	id         string
	cwd        string
	title      string
	model      string
	originForm string
	skip       bool
}

type CodexIndex struct {
	mu      sync.RWMutex
	rootDir string
	byID    map[string]string
	headers map[string]codexHeaderCache
}

func NewCodexIndex(rootDir string) *CodexIndex {
	if rootDir == "" {
		home, _ := os.UserHomeDir()
		rootDir = filepath.Join(home, ".codex", "sessions")
	}
	return &CodexIndex{
		rootDir: rootDir,
		byID:    make(map[string]string),
		headers: make(map[string]codexHeaderCache),
	}
}

// walkJSONLFiles recursively collects *.jsonl files using os.ReadDir so
// Windows directory junctions (e.g. ~/.codex/sessions -> D:\...) are followed
// reliably (filepath.WalkDir stops at junction roots because Lstat !IsDir).
func walkJSONLFiles(root string, maxDepth int, includeZstd bool, visit func(path string, info os.FileInfo)) {
	var walk func(dir string, depth int)
	walk = func(dir string, depth int) {
		if depth > maxDepth {
			return
		}
		entries, err := os.ReadDir(dir)
		if err != nil {
			return
		}
		for _, e := range entries {
			full := filepath.Join(dir, e.Name())
			if e.IsDir() || (e.Type()&os.ModeSymlink != 0) {
				if fi, err := os.Stat(full); err == nil && fi.IsDir() {
					walk(full, depth+1)
					continue
				}
			}
			if !strings.HasSuffix(e.Name(), ".jsonl") && !(includeZstd && strings.HasSuffix(e.Name(), ".jsonl.zst")) {
				continue
			}
			if info, err := e.Info(); err == nil {
				visit(full, info)
			}
		}
	}
	walk(root, 0)
}

func (c *CodexIndex) List(limit int) []SessionSummary {
	type fitem struct {
		path  string
		mtime time.Time
		size  int64
	}
	var files []fitem
	livePaths := make(map[string]bool)
	walkJSONLFiles(c.rootDir, 6, true, func(path string, info os.FileInfo) {
		if info.Size() == 0 {
			return
		}
		if strings.HasSuffix(path, ".jsonl") {
			livePaths[path] = true
		}
		files = append(files, fitem{path: path, mtime: info.ModTime(), size: info.Size()})
	})
	sort.SliceStable(files, func(i, j int) bool { return files[i].mtime.After(files[j].mtime) })
	indexNames := loadCodexIndexNames(filepath.Dir(c.rootDir))

	var out []SessionSummary
	hints := sync.OnceValue(func() map[string]codexRolloutHint {
		return codexRolloutHints(filepath.Dir(c.rootDir))
	})
	seenIDs := make(map[string]bool)
	c.mu.Lock()
	clear(c.byID)
	// An arbitrary number of newer internal rollouts can precede a user thread.
	// Apply the requested limit only after filtering and deduplicating.
	for _, f := range files {
		if live, ok := strings.CutSuffix(f.path, ".zst"); ok && livePaths[live] {
			continue
		}
		hc, cached := c.headers[f.path]
		if !cached || !hc.mtime.Equal(f.mtime) || hc.size != f.size {
			hc = codexHeaderCache{mtime: f.mtime, size: f.size, updatedAt: f.mtime}
			var hint codexRolloutHint
			if strings.HasSuffix(f.path, ".zst") {
				hint = hints()[filepath.Base(f.path)]
			}
			// Avoid decompressing thousands of internal reviews and subagents.
			hc.skip = hint.skip
			if !hc.skip {
				hc.id, hc.cwd, hc.title, hc.model, hc.originForm, hc.skip = peekCodexHeader(f.path)
				if hint.id != "" && hint.id == hc.id {
					if hc.title == "" {
						hc.title = hint.title
					}
					if !hint.updatedAt.IsZero() {
						hc.updatedAt = hint.updatedAt
					}
				}
			}
			c.headers[f.path] = hc
		}
		if hc.skip || hc.id == "" || seenIDs[hc.id] {
			continue
		}
		id, cwd, title, model := hc.id, hc.cwd, hc.title, hc.model
		if idxName, ok := indexNames[id]; ok {
			if strings.EqualFold(strings.TrimSpace(idxName), "guardian review") {
				continue
			}
			if idxName != "" && !isInternalCodexTitle(idxName) {
				title = cleanText(idxName)
			}
		}
		if title == "" || isInternalCodexTitle(title) {
			continue
		}
		seenIDs[id] = true
		c.byID[id] = f.path
		out = append(out, SessionSummary{
			ID:              "cdx_" + id,
			ProviderID:      "codex",
			ProjectName:     projectNameFromPath(cwd),
			Title:           title,
			Workdir:         cwd,
			Model:           model,
			Running:         isCodexFileRunning(f.path, f.mtime),
			RemoteSessionID: id,
			OriginForm:      hc.originForm,
			Source:          "local",
			UpdatedAt:       hc.updatedAt,
		})
	}
	c.mu.Unlock()
	sort.SliceStable(out, func(i, j int) bool { return out[i].UpdatedAt.After(out[j].UpdatedAt) })
	if limit > 0 && len(out) > limit {
		out = out[:limit]
	}
	return out
}

type codexDetailCacheEntry struct {
	mtime   time.Time
	size    int64
	cwd     string
	title   string
	model   string
	msgs    []store.Message
	savedAt time.Time
}

var (
	codexDetailMu    sync.RWMutex
	codexDetailCache = make(map[string]codexDetailCacheEntry)
)

func parseCodexSessionCached(path string, mtime time.Time, size int64) (cwd, title, model string, msgs []store.Message) {
	codexDetailMu.RLock()
	if e, ok := codexDetailCache[path]; ok && e.mtime.Equal(mtime) && e.size == size {
		out := append([]store.Message(nil), e.msgs...)
		codexDetailMu.RUnlock()
		return e.cwd, e.title, e.model, out
	}
	codexDetailMu.RUnlock()

	cwd, title, model, msgs = parseCodexSession(path)
	codexDetailMu.Lock()
	if len(codexDetailCache) >= 8 {
		var oldestKey string
		var oldestTime time.Time
		for k, v := range codexDetailCache {
			if oldestKey == "" || v.savedAt.Before(oldestTime) {
				oldestKey, oldestTime = k, v.savedAt
			}
		}
		if oldestKey != "" {
			delete(codexDetailCache, oldestKey)
		}
	}
	codexDetailCache[path] = codexDetailCacheEntry{
		mtime: mtime, size: size, cwd: cwd, title: title, model: model,
		msgs: append([]store.Message(nil), msgs...), savedAt: time.Now(),
	}
	codexDetailMu.Unlock()
	return cwd, title, model, msgs
}

func (c *CodexIndex) Load(rawID string) (*SessionDetail, error) {
	c.mu.RLock()
	path := c.byID[rawID]
	header := c.headers[path]
	c.mu.RUnlock()
	var info os.FileInfo
	var err error
	if path != "" {
		info, err = os.Stat(path)
	}
	if path == "" || os.IsNotExist(err) {
		c.List(0)
		c.mu.RLock()
		path = c.byID[rawID]
		header = c.headers[path]
		c.mu.RUnlock()
		if path == "" {
			return nil, errors.New("codex session not found")
		}
		info, err = os.Stat(path)
	}
	if err != nil {
		return nil, err
	}
	cwd, title, model, msgs := parseCodexSessionCached(path, info.ModTime(), info.Size())
	updatedAt := info.ModTime()
	if header.mtime.Equal(updatedAt) && header.size == info.Size() {
		updatedAt = header.updatedAt
	}
	if title == "" {
		title = header.title
	}
	if idxName := loadCodexIndexNames(filepath.Dir(c.rootDir))[rawID]; idxName != "" && !isInternalCodexTitle(idxName) {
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
			Running:         isCodexFileRunning(path, info.ModTime()),
			RemoteSessionID: rawID,
			OriginForm:      header.originForm,
			Source:          "local",
			UpdatedAt:       updatedAt,
		},
		Messages: msgs,
	}, nil
}

func isCodexFileRunning(path string, mtime time.Time) bool {
	if strings.HasSuffix(path, ".zst") || time.Since(mtime) > 25*time.Second {
		return false
	}
	f, err := os.Open(path)
	if err != nil {
		return false
	}
	defer f.Close()
	st, err := f.Stat()
	if err != nil || st.Size() == 0 {
		return false
	}
	const tailMax = 16 * 1024
	offset := st.Size() - tailMax
	if offset < 0 {
		offset = 0
	}
	buf := make([]byte, st.Size()-offset)
	n, _ := f.ReadAt(buf, offset)
	lines := strings.Split(strings.TrimSpace(string(buf[:n])), "\n")
	for i := len(lines) - 1; i >= 0; i-- {
		line := strings.TrimSpace(lines[i])
		if line == "" {
			continue
		}
		var row struct {
			Type    string          `json:"type"`
			Payload json.RawMessage `json:"payload"`
		}
		if json.Unmarshal([]byte(line), &row) != nil {
			continue
		}
		if row.Type == "event_msg" {
			var ev struct {
				Type string `json:"type"`
			}
			if json.Unmarshal(row.Payload, &ev) == nil {
				switch ev.Type {
				case "task_complete", "turn_aborted", "turn_complete", "agent_turn_complete":
					return false
				}
			}
		}
		if row.Type == "turn.completed" || row.Type == "thread.completed" {
			return false
		}
		return true
	}
	return false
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

var (
	codexXMLTagStartRe = regexp.MustCompile(`^<([a-zA-Z][a-zA-Z0-9_:-]{1,64})(?:\s[^>]*)?>`)
	codexMemCitationRe = regexp.MustCompile(`(?s)<oai-mem-citation>.*?</oai-mem-citation>`)
	codexDirectiveRe   = regexp.MustCompile(`(?m)^\s*::[a-zA-Z0-9_-]+\{[^\n]*\}\s*$`)
)

func isCodexSystemBlock(t string) bool {
	s := strings.TrimSpace(t)
	if s == "" {
		return true
	}
	low := strings.ToLower(s)
	for _, pfx := range []string{"# agents.md", "you are a ", "system:", "<turn_aborted"} {
		if strings.HasPrefix(low, pfx) {
			return true
		}
	}
	if m := codexXMLTagStartRe.FindStringSubmatch(s); len(m) == 2 {
		closeTag := "</" + m[1] + ">"
		if strings.HasSuffix(s, closeTag) {
			return true
		}
		// Even if truncated, known Codex wrapper tags start with <snake_case_tag> on line 1.
		firstLine := s
		if nl := strings.IndexByte(s, '\n'); nl >= 0 {
			firstLine = strings.TrimSpace(s[:nl])
		}
		if firstLine == m[0] && (strings.Contains(m[1], "_") || strings.EqualFold(m[1], "INSTRUCTIONS") || strings.EqualFold(m[1], "permissions") || strings.EqualFold(m[1], "skill")) {
			return true
		}
	}
	return false
}

func isInternalCodexTitle(t string) bool {
	s := strings.ToLower(strings.TrimSpace(t))
	if s == "" || s == "guardian review" {
		return true
	}
	if isCodexSystemBlock(t) {
		return true
	}
	return false
}

func classifyCodexOrigin(rawSource, originator string) string {
	s := strings.ToLower(strings.Trim(strings.TrimSpace(rawSource), `"`))
	o := strings.ToLower(strings.TrimSpace(originator))
	switch {
	case strings.Contains(s, "desktop") || strings.Contains(s, "vscode") || strings.Contains(s, "app") ||
		strings.Contains(o, "desktop") || strings.Contains(o, "vscode"):
		return "desktop"
	case s == "cli" || s == "exec" || strings.Contains(s, "cli") || strings.Contains(o, "cli"):
		return "cli"
	default:
		return ""
	}
}

// Use the same JSONL parser for live and compressed rollouts. Decode on demand
// so listing sessions only needs the first few records, even for large files.
func codexDecoder(f *os.File) (*zstd.Decoder, error) {
	return zstd.NewReader(f, zstd.WithDecoderConcurrency(1), zstd.WithDecoderMaxMemory(64<<20))
}

func peekCodexHeader(path string) (id, cwd, title, model, originForm string, skip bool) {
	f, err := os.Open(path)
	if err != nil {
		return "", "", "", "", "", true
	}
	defer f.Close()
	var r io.Reader = f
	if strings.HasSuffix(path, ".zst") {
		zr, err := codexDecoder(f)
		if err != nil {
			return "", "", "", "", "", true
		}
		defer zr.Close()
		r = zr
	}
	sc := bufio.NewScanner(r)
	sc.Buffer(make([]byte, 0, 64*1024), 4*1024*1024)
	for i := 0; i < 200 && sc.Scan(); i++ {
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
					ID            string          `json:"id"`
					CWD           string          `json:"cwd"`
					AgentNickname string          `json:"agent_nickname"`
					Originator    string          `json:"originator"`
					Source        json.RawMessage `json:"source"`
				}
				if json.Unmarshal(row.Payload, &meta) == nil {
					if strings.TrimSpace(meta.AgentNickname) != "" {
						return "", "", "", "", "", true
					}
					srcTrim := strings.TrimSpace(string(meta.Source))
					if strings.HasPrefix(srcTrim, "{") {
						return "", "", "", "", "", true
					}
					id, cwd = meta.ID, meta.CWD
					originForm = classifyCodexOrigin(srcTrim, meta.Originator)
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
		case "event_msg":
			if title == "" {
				var ev struct {
					Type    string `json:"type"`
					Message string `json:"message"`
				}
				if json.Unmarshal(row.Payload, &ev) == nil && ev.Type == "user_message" {
					if txt := cleanText(ev.Message); txt != "" && !isInternalCodexTitle(txt) {
						title = truncateTitle(txt, 36)
					}
				}
			}
		case "response_item":
			if title == "" {
				if role, txt := extractCodexMsg(row.Payload); role == "user" && txt != "" && !isInternalCodexTitle(txt) {
					title = truncateTitle(txt, 36)
				}
			}
		}
		if id != "" && title != "" && model != "" {
			break
		}
	}
	return id, cwd, title, model, originForm, false
}

const codexTailBytes = 4 << 20

// Compressed streams cannot seek. Keep the same bounded tail as plain JSONL,
// overwriting the oldest bytes in place instead of expanding the file on disk.
func compressedCodexTail(r io.Reader) (io.Reader, bool, error) {
	buf := make([]byte, codexTailBytes)
	blocks := 0
	for {
		n, err := io.ReadFull(r, buf)
		switch err {
		case nil:
			blocks++
		case io.EOF, io.ErrUnexpectedEOF:
			if blocks == 0 {
				return bytes.NewReader(buf[:n]), false, nil
			}
			return io.MultiReader(bytes.NewReader(buf[n:]), bytes.NewReader(buf[:n])), blocks > 1 || n > 0, nil
		default:
			return nil, false, err
		}
	}
}

func parseCodexSession(path string) (cwd, title, model string, msgs []store.Message) {
	_, hCwd, hTitle, hModel, _, _ := peekCodexHeader(path)
	cwd, title, model = hCwd, hTitle, hModel

	f, err := os.Open(path)
	if err != nil {
		return cwd, title, model, nil
	}
	defer f.Close()

	var r io.Reader = f
	var partial bool
	if strings.HasSuffix(path, ".zst") {
		zr, err := codexDecoder(f)
		if err != nil {
			return cwd, title, model, nil
		}
		r, partial, err = compressedCodexTail(zr)
		zr.Close()
		if err != nil {
			return cwd, title, model, nil
		}
	} else if st, err := f.Stat(); err == nil && st.Size() > codexTailBytes {
		_, _ = f.Seek(-codexTailBytes, io.SeekEnd)
		partial = true
	}
	if partial {
		br := bufio.NewReader(r)
		_, _ = br.ReadBytes('\n')
		r = br
	}
	sc := bufio.NewScanner(r)
	sc.Buffer(make([]byte, 0, 64*1024), 8*1024*1024)
	msgs = scanCodexMessages(sc, &cwd, &title, &model)
	if len(msgs) > 120 {
		msgs = msgs[len(msgs)-120:]
	}
	return cwd, title, model, msgs
}

func scanCodexMessages(sc *bufio.Scanner, cwd, title, model *string) []store.Message {
	var (
		msgs           []store.Message
		pendingThought strings.Builder
		pendingTools   []store.ToolStep
	)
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
		if row.Type == "session_meta" && *cwd == "" {
			var meta struct {
				CWD string `json:"cwd"`
			}
			if json.Unmarshal(row.Payload, &meta) == nil {
				*cwd = meta.CWD
			}
		} else if row.Type == "turn_context" {
			var tc struct {
				Model string `json:"model"`
			}
			if json.Unmarshal(row.Payload, &tc) == nil && tc.Model != "" {
				*model = tc.Model
			}
		} else if row.Type == "response_item" {
			if thought, step := extractCodexTrace(row.Payload); thought != "" || step != nil {
				if thought != "" && pendingThought.Len() < 4096 {
					if pendingThought.Len() > 0 {
						pendingThought.WriteString("\n")
					}
					pendingThought.WriteString(thought)
				}
				if step != nil && len(pendingTools) < 24 {
					pendingTools = append(pendingTools, *step)
				}
				continue
			}
			role, txt := extractCodexMsg(row.Payload)
			if txt == "" {
				continue
			}
			if role == "user" {
				pendingThought.Reset()
				pendingTools = nil
				if *title == "" && !isInternalCodexTitle(txt) {
					*title = truncateTitle(txt, 36)
				}
			}
			ts, _ := time.Parse(time.RFC3339, row.Timestamp)
			if ts.IsZero() {
				ts = time.Now()
			}
			idx++
			msg := store.Message{
				ID:        fmt.Sprintf("cm_%d", idx),
				Role:      role,
				Content:   txt,
				CreatedAt: ts,
			}
			if role == "assistant" {
				msg.Thought = trimTraceRunes(strings.TrimSpace(pendingThought.String()), 2400)
				if len(pendingTools) > 0 {
					msg.ToolSteps = append([]store.ToolStep(nil), pendingTools...)
				}
				pendingThought.Reset()
				pendingTools = nil
			}
			msgs = append(msgs, msg)
		}
	}
	return msgs
}

func extractCodexTrace(raw json.RawMessage) (string, *store.ToolStep) {
	var item struct {
		Type      string `json:"type"`
		Name      string `json:"name"`
		Arguments string `json:"arguments"`
		Input     string `json:"input"`
		Summary   []struct {
			Text string `json:"text"`
		} `json:"summary"`
	}
	if json.Unmarshal(raw, &item) != nil {
		return "", nil
	}
	switch item.Type {
	case "reasoning":
		var parts []string
		for _, s := range item.Summary {
			if t := strings.TrimSpace(s.Text); t != "" {
				parts = append(parts, t)
			}
		}
		return strings.Join(parts, "\n"), nil
	case "function_call", "custom_tool_call":
		name := strings.TrimSpace(item.Name)
		if name == "" {
			name = "tool"
		}
		argRaw := item.Arguments
		if strings.TrimSpace(argRaw) == "" {
			argRaw = item.Input
		}
		return "", &store.ToolStep{
			ToolName: trimTraceRunes(name, 80),
			Summary:  summarizeToolArgs(argRaw),
		}
	}
	return "", nil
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
		t := codexMemCitationRe.ReplaceAllString(c.Text, "")
		t = strings.TrimSpace(codexDirectiveRe.ReplaceAllString(t, ""))
		if t == "" || isCodexSystemBlock(t) {
			continue
		}
		if sb.Len() > 0 {
			sb.WriteString("\n")
		}
		sb.WriteString(cleanText(t))
	}
	return item.Role, strings.TrimSpace(sb.String())
}
