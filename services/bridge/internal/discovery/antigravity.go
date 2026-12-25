package discovery

import (
	"bufio"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/store"
)

type agyMetaCacheEntry struct {
	trMtime     time.Time
	title       string
	model       string
	artifactCnt int
	scannedAt   time.Time
}

var (
	agyMetaMu    sync.RWMutex
	agyMetaCache = make(map[string]agyMetaCacheEntry)
)

func cachedAntigravityMeta(dir, tr string, trMtime time.Time, fallbackTitle bool) (title, model string, artCnt int) {
	agyMetaMu.RLock()
	if e, ok := agyMetaCache[dir]; ok && e.trMtime.Equal(trMtime) && time.Since(e.scannedAt) < 2*time.Minute {
		agyMetaMu.RUnlock()
		return e.title, e.model, e.artifactCnt
	}
	agyMetaMu.RUnlock()

	if fallbackTitle {
		title = firstAntigravityTitle(tr)
	}
	model = latestAntigravityModel(tr)
	artCnt = len(ScanArtifacts(dir))
	agyMetaMu.Lock()
	agyMetaCache[dir] = agyMetaCacheEntry{
		trMtime:     trMtime,
		title:       title,
		model:       model,
		artifactCnt: artCnt,
		scannedAt:   time.Now(),
	}
	agyMetaMu.Unlock()
	return title, model, artCnt
}

func DefaultAntigravityBrainDir() string {
	home, _ := os.UserHomeDir()
	return filepath.Join(home, ".gemini", "antigravity", "brain")
}

func antigravityOriginFromBrainDir(brainDir string) string {
	if strings.EqualFold(filepath.Base(filepath.Dir(filepath.Clean(brainDir))), "antigravity-cli") {
		return "cli"
	}
	return "desktop"
}

func siblingAntigravityCLIBrainDir(brainDir string) string {
	parent := filepath.Dir(strings.TrimRight(brainDir, `/\`))
	if !strings.EqualFold(filepath.Base(parent), "antigravity") {
		return ""
	}
	cand := filepath.Join(filepath.Dir(parent), "antigravity-cli", "brain")
	if st, err := os.Stat(cand); err == nil && st.IsDir() {
		return cand
	}
	return ""
}

func ListAntigravitySessions(brainDir string, limit int) []SessionSummary {
	out := listAntigravityFromDir(brainDir, limit)
	if cliDir := siblingAntigravityCLIBrainDir(brainDir); cliDir != "" {
		seen := make(map[string]string, len(out))
		for _, item := range out {
			seen[item.RemoteSessionID] = item.Workdir
		}
		for _, item := range listAntigravityFromDir(cliDir, limit) {
			if dir, ok := seen[item.RemoteSessionID]; ok && dir == item.Workdir && sameTranscript(brainDir, cliDir, item.RemoteSessionID) {
				continue
			}
			out = append(out, item)
		}
		sort.Slice(out, func(i, j int) bool { return out[i].UpdatedAt.After(out[j].UpdatedAt) })
		if limit > 0 && len(out) > limit {
			out = out[:limit]
		}
	}
	return out
}

func listAntigravityFromDir(brainDir string, limit int) []SessionSummary {
	origin := antigravityOriginFromBrainDir(brainDir)
	if rows := queryAntigravitySummaries(brainDir, limit); len(rows) > 0 {
		out := make([]SessionSummary, 0, len(rows))
		for _, r := range rows {
			dir := filepath.Join(brainDir, r.ID)
			tr := filepath.Join(dir, ".system_generated", "logs", "transcript.jsonl")
			trInfo, err := os.Stat(tr)
			if err != nil {
				continue
			}
			cachedTitle, model, artCnt := cachedAntigravityMeta(dir, tr, trInfo.ModTime(), r.Title == "")
			title := r.Title
			if title == "" {
				title = cachedTitle
			}
			if title == "" {
				continue
			}
			running := r.Running || time.Since(trInfo.ModTime()) < 12*time.Second
			updatedAt := r.UpdatedAt
			if trInfo.ModTime().After(updatedAt) {
				updatedAt = trInfo.ModTime()
			}
			out = append(out, SessionSummary{
				ID:              AntigravityID(r.ID, origin),
				ProviderID:      "antigravity",
				ProjectName:     r.ProjectName,
				Title:           title,
				Workdir:         r.Workdir,
				Model:           model,
				Running:         running,
				RemoteSessionID: r.ID,
				OriginForm:      origin,
				Source:          "local",
				ArtifactCount:   artCnt,
				UpdatedAt:       updatedAt,
			})
		}
		return out
	}
	return listAntigravityFallback(brainDir, limit)
}

func listAntigravityFallback(brainDir string, limit int) []SessionSummary {
	entries, err := os.ReadDir(brainDir)
	if err != nil {
		return nil
	}
	type cand struct {
		id         string
		dir        string
		transcript string
		mtime      time.Time
	}
	var cands []cand
	for _, e := range entries {
		if !e.IsDir() {
			continue
		}
		dir := filepath.Join(brainDir, e.Name())
		tr := filepath.Join(dir, ".system_generated", "logs", "transcript.jsonl")
		info, err := os.Stat(tr)
		if err != nil {
			continue
		}
		cands = append(cands, cand{id: e.Name(), dir: dir, transcript: tr, mtime: info.ModTime()})
	}
	sort.Slice(cands, func(i, j int) bool { return cands[i].mtime.After(cands[j].mtime) })
	if limit > 0 && len(cands) > limit {
		cands = cands[:limit]
	}

	out := make([]SessionSummary, 0, len(cands))
	for _, c := range cands {
		title := firstAntigravityTitle(c.transcript)
		if title == "" {
			title = "Antigravity " + c.id[:min(8, len(c.id))]
		}
		arts := ScanArtifacts(c.dir)
		out = append(out, SessionSummary{
			ID:              AntigravityID(c.id, antigravityOriginFromBrainDir(brainDir)),
			ProviderID:      "antigravity",
			Title:           title,
			ProjectName:     "未分组",
			Running:         time.Since(c.mtime) < 12*time.Second,
			RemoteSessionID: c.id,
			OriginForm:      antigravityOriginFromBrainDir(brainDir),
			Source:          "local",
			ArtifactCount:   len(arts),
			UpdatedAt:       c.mtime,
		})
	}
	return out
}

type agyTranscriptCacheEntry struct {
	mtime   time.Time
	size    int64
	offset  int64
	nextIdx int
	msgs    []store.Message
	title   string
	model   string
	savedAt time.Time
}

var (
	agyTranscriptMu     sync.RWMutex
	agyTranscriptCache  = make(map[string]agyTranscriptCacheEntry)
	agyTranscriptFileMu sync.Mutex
	agyTranscriptLocks  = make(map[string]*sync.Mutex)
)

func lockTranscriptPath(trPath string) func() {
	agyTranscriptFileMu.Lock()
	mu, ok := agyTranscriptLocks[trPath]
	if !ok {
		mu = &sync.Mutex{}
		agyTranscriptLocks[trPath] = mu
	}
	agyTranscriptFileMu.Unlock()
	mu.Lock()
	return mu.Unlock
}

func parseAntigravityTranscriptCached(trPath string, mtime time.Time, size int64) ([]store.Message, string, string) {
	agyTranscriptMu.RLock()
	if e, ok := agyTranscriptCache[trPath]; ok && e.mtime.Equal(mtime) && e.size == size {
		out := append([]store.Message(nil), e.msgs...)
		agyTranscriptMu.RUnlock()
		return out, e.title, e.model
	}
	agyTranscriptMu.RUnlock()

	unlock := lockTranscriptPath(trPath)
	defer unlock()

	agyTranscriptMu.RLock()
	prev, hasPrev := agyTranscriptCache[trPath]
	agyTranscriptMu.RUnlock()
	if hasPrev && prev.mtime.Equal(mtime) && prev.size == size {
		return append([]store.Message(nil), prev.msgs...), prev.title, prev.model
	}

	var baseMsgs []store.Message
	var startOffset int64
	var startIdx int
	var title, model string
	if hasPrev && prev.offset > 0 && size >= prev.offset {
		baseMsgs = append([]store.Message(nil), prev.msgs...)
		startOffset = prev.offset
		startIdx = prev.nextIdx
		title = prev.title
		model = prev.model
	}

	msgs, title, model, newOffset, newIdx := parseAntigravityTranscriptFromOffset(
		trPath, startOffset, baseMsgs, title, model, startIdx,
	)
	agyTranscriptMu.Lock()
	if len(agyTranscriptCache) >= 12 {
		var oldestKey string
		var oldestTime time.Time
		for k, v := range agyTranscriptCache {
			if oldestKey == "" || v.savedAt.Before(oldestTime) {
				oldestKey, oldestTime = k, v.savedAt
			}
		}
		if oldestKey != "" {
			delete(agyTranscriptCache, oldestKey)
		}
	}
	agyTranscriptCache[trPath] = agyTranscriptCacheEntry{
		mtime: mtime, size: size, offset: newOffset, nextIdx: newIdx,
		msgs:  append([]store.Message(nil), msgs...),
		title: title, model: model, savedAt: time.Now(),
	}
	agyTranscriptMu.Unlock()
	return msgs, title, model
}

var ErrAmbiguousAntigravitySession = errors.New("该会话在桌面端和 CLI 中均存在，请刷新列表并重新选择来源")

// Only the public ID includes the data root. The provider and its database
// always use the original, unmodified conversation ID.
func AntigravityID(rawID, origin string) string {
	if origin == "desktop" || origin == "cli" {
		return "agy_~" + origin + "~" + rawID
	}
	return "agy_" + rawID
}

func transcriptInfo(brain, id string) (os.FileInfo, error) {
	return os.Stat(filepath.Join(brain, id, ".system_generated", "logs", "transcript.jsonl"))
}

func sameTranscript(a, b, id string) bool {
	left, err := transcriptInfo(a, id)
	right, err2 := transcriptInfo(b, id)
	return err == nil && err2 == nil && os.SameFile(left, right)
}

// ResolveAntigravityOrigin upgrades legacy unqualified IDs only when a
// transcript exists and the two data roots do not disagree.
func ResolveAntigravityOrigin(brainDir, suffix string) (string, error) {
	dir, err := AntigravitySessionDir(brainDir, suffix)
	if err != nil {
		return "", err
	}
	if _, err := transcriptInfo(filepath.Dir(dir), filepath.Base(dir)); err != nil {
		return "", err
	}
	return antigravityOriginFromBrainDir(filepath.Dir(dir)), nil
}

// A legacy bookmark can only select a unique history. Never silently fall
// back to a sibling root when an explicitly selected transcript disappears.
func AntigravitySessionDir(brainDir, suffix string) (string, error) {
	rawID, form := suffix, ""
	for _, origin := range []string{"desktop", "cli"} {
		if id, ok := strings.CutPrefix(suffix, "~"+origin+"~"); ok {
			rawID, form = id, origin
			break
		}
	}
	if brainDir == "" || rawID == "" || rawID == "." || !filepath.IsLocal(rawID) || strings.Contains(rawID, "..") || strings.ContainsAny(rawID, `/\`) {
		return "", errors.New("invalid session id")
	}
	primary := antigravityOriginFromBrainDir(brainDir)
	if form == primary || primary == "cli" {
		if form != "" && form != primary {
			return "", os.ErrNotExist
		}
		return filepath.Join(brainDir, rawID), nil
	}
	cli := siblingAntigravityCLIBrainDir(brainDir)
	if cli == "" {
		if form == "cli" {
			return "", os.ErrNotExist
		}
		return filepath.Join(brainDir, rawID), nil
	}
	left, err := transcriptInfo(brainDir, rawID)
	right, cliErr := transcriptInfo(cli, rawID)
	if err == nil && cliErr == nil && os.SameFile(left, right) {
		a, _ := queryAntigravitySummaryByID(brainDir, rawID)
		b, _ := queryAntigravitySummaryByID(cli, rawID)
		if a.Workdir == b.Workdir {
			return filepath.Join(brainDir, rawID), nil
		}
	}
	if form == "cli" {
		return filepath.Join(cli, rawID), nil
	}
	if err != nil && !os.IsNotExist(err) {
		return "", err
	}
	if cliErr != nil && !os.IsNotExist(cliErr) {
		return "", cliErr
	}
	if err == nil && cliErr == nil {
		return "", ErrAmbiguousAntigravitySession
	}
	if cliErr == nil {
		return filepath.Join(cli, rawID), nil
	}
	return filepath.Join(brainDir, rawID), nil
}

func LoadAntigravitySession(brainDir, rawID string) (*SessionDetail, error) {
	dir, err := AntigravitySessionDir(brainDir, rawID)
	if err != nil {
		return nil, err
	}
	brainDir = filepath.Dir(dir)
	rawID = filepath.Base(dir)
	tr := filepath.Join(dir, ".system_generated", "logs", "transcript.jsonl")
	info, err := os.Stat(tr)
	if err != nil {
		return nil, err
	}
	msgs, title, model := parseAntigravityTranscriptCached(tr, info.ModTime(), info.Size())
	proj := "未分组"
	// The transcript lives in the agent's private brain, never a fallback
	// project grant. Only a known workspace can make this session editable.
	workdir := ""
	running := false
	if r, ok := queryAntigravitySummaryByID(brainDir, rawID); ok {
		if r.Title != "" {
			title = r.Title
		}
		proj = r.ProjectName
		workdir = r.Workdir
		running = r.Running
	}
	running = running || time.Since(info.ModTime()) < 12*time.Second
	if title == "" {
		title = "Antigravity " + rawID[:min(8, len(rawID))]
	}
	arts := ScanArtifacts(dir)
	return &SessionDetail{
		SessionSummary: SessionSummary{
			ID:              AntigravityID(rawID, antigravityOriginFromBrainDir(brainDir)),
			ProviderID:      "antigravity",
			ProjectName:     proj,
			Title:           title,
			Workdir:         workdir,
			Model:           model,
			Running:         running,
			RemoteSessionID: rawID,
			OriginForm:      antigravityOriginFromBrainDir(brainDir),
			Source:          "local",
			ArtifactCount:   len(arts),
			UpdatedAt:       info.ModTime(),
		},
		Messages:  msgs,
		Artifacts: arts,
	}, nil
}

func ScanArtifacts(rootDir string) []ArtifactItem {
	var out []ArtifactItem
	_ = filepath.WalkDir(rootDir, func(path string, d os.DirEntry, err error) error {
		if err != nil {
			return nil
		}
		rel, err := filepath.Rel(rootDir, path)
		if err != nil || rel == "." {
			return nil
		}
		if d.IsDir() {
			if strings.HasPrefix(d.Name(), ".") || d.Name() == "scratch" || strings.Count(rel, string(os.PathSeparator)) >= 2 {
				return filepath.SkipDir
			}
			return nil
		}
		if strings.HasPrefix(d.Name(), ".") {
			return nil
		}
		kind := classifyArtifact(d.Name())
		if kind == "file" {
			return nil
		}
		info, err := d.Info()
		if err != nil {
			return nil
		}
		out = append(out, ArtifactItem{
			Path:      filepath.ToSlash(rel),
			Name:      d.Name(),
			Kind:      kind,
			Size:      info.Size(),
			UpdatedAt: info.ModTime(),
		})
		return nil
	})
	sort.Slice(out, func(i, j int) bool { return out[i].UpdatedAt.After(out[j].UpdatedAt) })
	return out
}

func ResolveSafeArtifactPath(sessionDir, relPath string) (string, error) {
	cleaned := filepath.Clean(filepath.FromSlash(relPath))
	if cleaned == "." || strings.HasPrefix(cleaned, "..") || filepath.IsAbs(cleaned) {
		return "", errors.New("invalid artifact path")
	}
	full := filepath.Join(sessionDir, cleaned)
	rel, err := filepath.Rel(sessionDir, full)
	if err != nil || strings.HasPrefix(rel, "..") {
		return "", errors.New("artifact outside session dir")
	}
	return full, nil
}

func firstAntigravityTitle(trPath string) string {
	f, err := os.Open(trPath)
	if err != nil {
		return ""
	}
	defer f.Close()
	sc := bufio.NewScanner(f)
	sc.Buffer(make([]byte, 0, 64*1024), 4*1024*1024)
	for i := 0; i < 40 && sc.Scan(); i++ {
		var row struct {
			Type    string `json:"type"`
			Content string `json:"content"`
		}
		if json.Unmarshal(sc.Bytes(), &row) == nil && row.Type == "USER_INPUT" {
			if txt := extractUserRequest(row.Content); txt != "" {
				return truncateTitle(txt, 36)
			}
		}
	}
	return ""
}

func latestAntigravityModel(trPath string) string {
	f, err := os.Open(trPath)
	if err != nil {
		return ""
	}
	defer f.Close()
	sc := bufio.NewScanner(f)
	sc.Buffer(make([]byte, 0, 64*1024), 4*1024*1024)
	var model string
	for i := 0; i < 60 && sc.Scan(); i++ {
		var row struct {
			Model string `json:"model"`
		}
		if json.Unmarshal(sc.Bytes(), &row) == nil && row.Model != "" {
			model = row.Model
		}
	}
	return model
}

func parseAntigravityTranscript(trPath string) ([]store.Message, string, string) {
	msgs, title, model, _, _ := parseAntigravityTranscriptFromOffset(trPath, 0, nil, "", "", 0)
	return msgs, title, model
}

func parseAntigravityTranscriptFromOffset(
	trPath string,
	startOffset int64,
	baseMsgs []store.Message,
	title string,
	model string,
	idx int,
) ([]store.Message, string, string, int64, int) {
	f, err := os.Open(trPath)
	if err != nil {
		return baseMsgs, title, model, startOffset, idx
	}
	defer f.Close()
	if startOffset > 0 {
		if _, err := f.Seek(startOffset, io.SeekStart); err != nil {
			startOffset = 0
			baseMsgs = nil
			idx = 0
			_, _ = f.Seek(0, io.SeekStart)
		}
	}
	reader := bufio.NewReaderSize(f, 64*1024)
	msgs := baseMsgs
	committedOffset := startOffset
	for {
		line, readErr := reader.ReadBytes('\n')
		hasNewline := len(line) > 0 && line[len(line)-1] == '\n'
		if len(line) > 0 {
			var row struct {
				Type      string `json:"type"`
				Content   string `json:"content"`
				Model     string `json:"model"`
				CreatedAt string `json:"created_at"`
			}
			if json.Unmarshal(line, &row) == nil {
				if row.Model != "" {
					model = row.Model
				}
				if strings.TrimSpace(row.Content) != "" {
					ts, _ := time.Parse(time.RFC3339, row.CreatedAt)
					if ts.IsZero() {
						ts = time.Now()
					}
					switch row.Type {
					case "USER_INPUT":
						if txt := extractUserRequest(row.Content); txt != "" {
							if title == "" {
								title = truncateTitle(txt, 36)
							}
							idx++
							msgs = append(msgs, store.Message{ID: fmt.Sprintf("u_%d", idx), Role: "user", Content: txt, CreatedAt: ts})
						}
					case "PLANNER_RESPONSE":
						idx++
						msgs = append(msgs, store.Message{ID: fmt.Sprintf("a_%d", idx), Role: "assistant", Content: strings.TrimSpace(row.Content), CreatedAt: ts})
					}
				}
			}
			if hasNewline {
				committedOffset += int64(len(line))
			}
		}
		if readErr != nil {
			break
		}
	}
	return msgs, title, model, committedOffset, idx
}

func extractUserRequest(raw string) string {
	const startTag = "<USER_REQUEST>"
	const endTag = "</USER_REQUEST>"
	if s := strings.Index(raw, startTag); s >= 0 {
		rest := raw[s+len(startTag):]
		if e := strings.Index(rest, endTag); e >= 0 {
			return strings.TrimSpace(rest[:e])
		}
		return strings.TrimSpace(rest)
	}
	return strings.TrimSpace(raw)
}
