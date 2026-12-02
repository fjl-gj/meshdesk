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
	agyModelLoaded  time.Time
	agyModelLoading bool
)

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
			modelCacheMu.Lock()
			agyModelCache = out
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
			modelCacheMu.Lock()
			if len(agyModelCache) == 0 {
				agyModelCache = disk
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
		raw, err := os.ReadFile(p)
		if err != nil {
			continue
		}
		var doc struct {
			Models []struct {
				Slug        string `json:"slug"`
				ID          string `json:"id"`
				DisplayName string `json:"display_name"`
				Name        string `json:"name"`
				Visibility  string `json:"visibility"`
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
			out = append(out, ModelOption{ID: id, Name: name})
			if len(out) >= 24 {
				break
			}
		}
		if len(out) > 0 {
			return out
		}
	}
	return nil
}
