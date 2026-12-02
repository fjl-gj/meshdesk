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
)

var (
	modelCacheMu   sync.RWMutex
	agyModelCache  []ModelOption
	agyModelLoaded time.Time
)

func fetchAntigravityModels(bin string) []ModelOption {
	if bin == "" {
		return nil
	}
	modelCacheMu.RLock()
	if len(agyModelCache) > 0 && time.Since(agyModelLoaded) < 10*time.Minute {
		out := append([]ModelOption(nil), agyModelCache...)
		modelCacheMu.RUnlock()
		return out
	}
	modelCacheMu.RUnlock()

	ctx, cancel := context.WithTimeout(context.Background(), 6*time.Second)
	defer cancel()
	raw, err := exec.CommandContext(ctx, bin, "models").Output()
	if err != nil {
		return nil
	}
	var out []ModelOption
	for _, line := range strings.Split(string(raw), "\n") {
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
	if len(out) > 0 {
		modelCacheMu.Lock()
		agyModelCache = out
		agyModelLoaded = time.Now()
		modelCacheMu.Unlock()
	}
	return out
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
