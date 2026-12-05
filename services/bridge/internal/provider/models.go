package provider

import (
	"context"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/procutil"
)

var (
	modelCacheMu    sync.RWMutex
	agyModelCache   []ModelOption
	agyRawIDSet     map[string]bool
	agyModelLoaded  time.Time
	agyModelLoading bool

	codexModelsMu    sync.RWMutex
	codexModelsCache []ModelOption
	codexModelsPath  string
	codexModelsMtime time.Time
	codexModelsSize  int64
)

var effortOrder = []string{"low", "medium", "high", "xhigh", "max", "ultra"}

func normalizeEffort(raw string) string {
	switch strings.ToLower(strings.TrimSpace(raw)) {
	case "off", "none":
		return "off"
	case "low":
		return "low"
	case "medium", "med":
		return "medium"
	case "high":
		return "high"
	case "xhigh", "extra_high":
		return "xhigh"
	case "max":
		return "max"
	case "ultra":
		return "ultra"
	default:
		return ""
	}
}

func splitEffortSuffix(id, name string) (baseID, baseName, effort string) {
	lowerID := strings.ToLower(strings.TrimSpace(id))
	for _, suf := range []string{"-xhigh", "-medium", "-high", "-low", "-max"} {
		if strings.HasSuffix(lowerID, suf) {
			effort = strings.TrimPrefix(suf, "-")
			baseID = id[:len(id)-len(suf)]
			baseName = stripEffortLabel(name)
			return baseID, baseName, effort
		}
	}
	return id, name, ""
}

func stripEffortLabel(name string) string {
	s := strings.TrimSpace(name)
	for _, tail := range []string{" (Low)", " (Medium)", " (High)", " (XHigh)", " (Max)", " (low)", " (medium)", " (high)", " (xhigh)", " (max)"} {
		if strings.HasSuffix(s, tail) {
			return strings.TrimSpace(strings.TrimSuffix(s, tail))
		}
	}
	return s
}

func groupAntigravityModels(raw []ModelOption) ([]ModelOption, map[string]bool) {
	rawSet := make(map[string]bool, len(raw))
	type grp struct {
		opt     ModelOption
		efforts map[string]bool
	}
	order := make([]string, 0, len(raw))
	groups := make(map[string]*grp)

	for _, m := range raw {
		rawSet[m.ID] = true
		baseID, baseName, eff := splitEffortSuffix(m.ID, m.Name)
		g, ok := groups[baseID]
		if !ok {
			g = &grp{
				opt:     ModelOption{ID: baseID, Name: baseName},
				efforts: make(map[string]bool),
			}
			groups[baseID] = g
			order = append(order, baseID)
		}
		if eff != "" {
			g.efforts[eff] = true
		}
		for _, lv := range m.ReasoningLevels {
			if n := normalizeEffort(lv); n != "" {
				g.efforts[n] = true
			}
		}
	}
	out := make([]ModelOption, 0, len(order))
	for _, id := range order {
		g := groups[id]
		if len(g.efforts) > 0 {
			for _, lv := range effortOrder {
				if g.efforts[lv] {
					g.opt.ReasoningLevels = append(g.opt.ReasoningLevels, lv)
				}
			}
			if g.efforts["medium"] {
				g.opt.DefaultReasoning = "medium"
			} else if len(g.opt.ReasoningLevels) > 0 {
				g.opt.DefaultReasoning = g.opt.ReasoningLevels[0]
			}
		}
		out = append(out, g.opt)
	}
	return out, rawSet
}

func resolveAntigravityModelAndEffort(model, effort string) (string, string) {
	m := strings.TrimSpace(model)
	eff := normalizeEffort(effort)
	if m == "" || strings.HasPrefix(m, "MODEL_") {
		return "", eff
	}
	modelCacheMu.RLock()
	rawSet := agyRawIDSet
	modelCacheMu.RUnlock()

	if eff != "" && rawSet != nil {
		cand := m + "-" + eff
		if rawSet[cand] {
			return cand, eff
		}
	}
	if rawSet != nil && rawSet[m] {
		return m, eff
	}
	for _, lv := range []string{"medium", "high", "low", "xhigh"} {
		if rawSet != nil && rawSet[m+"-"+lv] {
			if eff == "" {
				eff = lv
			}
			return m + "-" + lv, eff
		}
	}
	return m, eff
}

func agyModelsCachePath() string {
	home, _ := os.UserHomeDir()
	if home == "" {
		return ""
	}
	return filepath.Join(home, ".meshdesk", "agy_models_cache.json")
}

func loadAgyModelsDiskCache() []ModelOption {
	p := agyModelsCachePath()
	if p == "" {
		return nil
	}
	raw, err := os.ReadFile(p)
	if err != nil {
		return nil
	}
	var out []ModelOption
	if json.Unmarshal(raw, &out) != nil {
		return nil
	}
	return out
}

func saveAgyModelsDiskCache(models []ModelOption) {
	p := agyModelsCachePath()
	if p == "" || len(models) == 0 {
		return
	}
	_ = os.MkdirAll(filepath.Dir(p), 0700)
	if raw, err := json.Marshal(models); err == nil {
		_ = os.WriteFile(p, raw, 0600)
	}
}

func refreshAntigravityModelsAsync(bin string) {
	modelCacheMu.Lock()
	if agyModelLoading {
		modelCacheMu.Unlock()
		return
	}
	agyModelLoading = true
	modelCacheMu.Unlock()

	go func() {
		defer func() {
			modelCacheMu.Lock()
			agyModelLoading = false
			modelCacheMu.Unlock()
		}()
		ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
		defer cancel()
		raw, err := procutil.HideWindow(exec.CommandContext(ctx, bin, "models")).Output()
		if err != nil {
			return
		}
		out := parseAgyModelsOutput(string(raw))
		if len(out) > 0 {
			grouped, rawSet := groupAntigravityModels(out)
			modelCacheMu.Lock()
			agyModelCache = grouped
			agyRawIDSet = rawSet
			agyModelLoaded = time.Now()
			modelCacheMu.Unlock()
			saveAgyModelsDiskCache(out)
		}
	}()
}

func parseAgyModelsOutput(raw string) []ModelOption {
	var out []ModelOption
	for _, line := range strings.Split(raw, "\n") {
		line = strings.TrimSpace(line)
		if line == "" || strings.HasPrefix(line, "Fetching") {
			continue
		}
		parts := strings.SplitN(line, "\t", 2)
		id := strings.TrimSpace(parts[0])
		if id == "" || strings.Contains(id, " ") {
			continue
		}
		name := id
		if len(parts) == 2 && strings.TrimSpace(parts[1]) != "" {
			name = strings.TrimSpace(parts[1])
		}
		out = append(out, ModelOption{ID: id, Name: name})
	}
	return out
}

func fetchAntigravityModels(bin string) []ModelOption {
	if bin == "" {
		return nil
	}
	modelCacheMu.RLock()
	cached := append([]ModelOption(nil), agyModelCache...)
	stale := len(cached) == 0 || time.Since(agyModelLoaded) >= 15*time.Minute
	modelCacheMu.RUnlock()

	if len(cached) == 0 {
		if disk := loadAgyModelsDiskCache(); len(disk) > 0 {
			grouped, rawSet := groupAntigravityModels(disk)
			modelCacheMu.Lock()
			if len(agyModelCache) == 0 {
				agyModelCache = grouped
				agyRawIDSet = rawSet
			}
			cached = append([]ModelOption(nil), agyModelCache...)
			modelCacheMu.Unlock()
		}
	}
	if stale {
		refreshAntigravityModelsAsync(bin)
	}
	return cached
}

func fetchCodexModels() []ModelOption {
	home, _ := os.UserHomeDir()
	candidates := []string{
		filepath.Join(home, ".codex", "models_cache.json"),
		filepath.Join(home, ".codex", "models.json"),
	}
	for _, p := range candidates {
		info, err := os.Stat(p)
		if err != nil {
			continue
		}
		codexModelsMu.RLock()
		if codexModelsPath == p && codexModelsMtime.Equal(info.ModTime()) && codexModelsSize == info.Size() && len(codexModelsCache) > 0 {
			cached := append([]ModelOption(nil), codexModelsCache...)
			codexModelsMu.RUnlock()
			return cached
		}
		codexModelsMu.RUnlock()

		raw, err := os.ReadFile(p)
		if err != nil {
			continue
		}
		var doc struct {
			Models []struct {
				Slug                    string `json:"slug"`
				ID                      string `json:"id"`
				DisplayName             string `json:"display_name"`
				Name                    string `json:"name"`
				Visibility              string `json:"visibility"`
				DefaultReasoningLevel   string `json:"default_reasoning_level"`
				SupportedReasoningLevel []struct {
					Effort string `json:"effort"`
				} `json:"supported_reasoning_levels"`
			} `json:"models"`
		}
		if json.Unmarshal(raw, &doc) != nil || len(doc.Models) == 0 {
			continue
		}
		var out []ModelOption
		seen := make(map[string]bool)
		for _, m := range doc.Models {
			if m.Visibility == "hide" {
				continue
			}
			id := m.Slug
			if id == "" {
				id = m.ID
			}
			if id == "" || seen[id] {
				continue
			}
			seen[id] = true
			name := m.DisplayName
			if name == "" {
				name = m.Name
			}
			if name == "" {
				name = id
			}
			var levels []string
			lvSeen := make(map[string]bool)
			for _, rl := range m.SupportedReasoningLevel {
				if n := normalizeEffort(rl.Effort); n != "" && !lvSeen[n] {
					lvSeen[n] = true
					levels = append(levels, n)
				}
			}
			defLv := normalizeEffort(m.DefaultReasoningLevel)
			if defLv == "" && len(levels) > 0 {
				defLv = levels[0]
			}
			out = append(out, ModelOption{
				ID:               id,
				Name:             name,
				ReasoningLevels:  levels,
				DefaultReasoning: defLv,
			})
			if len(out) >= 16 {
				break
			}
		}
		if len(out) > 0 {
			codexModelsMu.Lock()
			codexModelsPath = p
			codexModelsMtime = info.ModTime()
			codexModelsSize = info.Size()
			codexModelsCache = append([]ModelOption(nil), out...)
			codexModelsMu.Unlock()
			return out
		}
	}
	return nil
}
