package provider

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/procutil"
)

// ProviderPref stores user-level overrides for a local AI coding agent.
type ProviderPref struct {
	Disabled          bool     `json:"disabled,omitempty"`
	BinaryPath        string   `json:"binaryPath,omitempty"`
	PreferredRuntime  string   `json:"preferredRuntime,omitempty"` // "" (auto) | "desktop" | "cli"
	DesktopBinaryPath string   `json:"desktopBinaryPath,omitempty"`
	CLIBinaryPath     string   `json:"cliBinaryPath,omitempty"`
	CustomModels      []string `json:"customModels,omitempty"`
	DefaultModel      string   `json:"defaultModel,omitempty"`
}

func NormalizePreferredRuntime(v string) string {
	switch strings.ToLower(strings.TrimSpace(v)) {
	case "desktop":
		return "desktop"
	case "cli":
		return "cli"
	default:
		return ""
	}
}

var (
	prefsMu     sync.RWMutex
	prefsLoaded bool
	prefsFile   string
	prefsMap    = map[string]ProviderPref{}
)

func defaultPrefsFilePath() string {
	home, err := os.UserHomeDir()
	if err != nil || strings.TrimSpace(home) == "" {
		return ""
	}
	return filepath.Join(home, ".meshdesk", "provider-prefs.json")
}

// SetProviderPrefsPath overrides the persistence file path (used by tests or custom data dir).
func SetProviderPrefsPath(path string) {
	prefsMu.Lock()
	prefsFile = strings.TrimSpace(path)
	prefsLoaded = false
	prefsMap = map[string]ProviderPref{}
	prefsMu.Unlock()
}

func ensurePrefsLoadedLocked() {
	if prefsLoaded {
		return
	}
	prefsLoaded = true
	p := prefsFile
	if p == "" {
		p = defaultPrefsFilePath()
	}
	if p == "" {
		return
	}
	raw, err := os.ReadFile(p)
	if err != nil {
		return
	}
	var m map[string]ProviderPref
	if json.Unmarshal(raw, &m) == nil && m != nil {
		prefsMap = m
	}
}

func GetProviderPref(id string) ProviderPref {
	id = strings.ToLower(strings.TrimSpace(id))
	prefsMu.Lock()
	ensurePrefsLoadedLocked()
	p := prefsMap[id]
	prefsMu.Unlock()
	return p
}

func SaveProviderPref(id string, pref ProviderPref) (ProviderPref, error) {
	id = strings.ToLower(strings.TrimSpace(id))
	if id == "" {
		return ProviderPref{}, fmt.Errorf("provider id is required")
	}
	pref.BinaryPath = strings.TrimSpace(pref.BinaryPath)
	pref.DesktopBinaryPath = strings.TrimSpace(pref.DesktopBinaryPath)
	pref.CLIBinaryPath = strings.TrimSpace(pref.CLIBinaryPath)
	pref.PreferredRuntime = NormalizePreferredRuntime(pref.PreferredRuntime)
	for _, checkPath := range []string{pref.BinaryPath, pref.DesktopBinaryPath, pref.CLIBinaryPath} {
		if checkPath != "" {
			st, err := os.Stat(checkPath)
			if err != nil || st.IsDir() {
				return ProviderPref{}, fmt.Errorf("未找到可执行文件：%s", checkPath)
			}
		}
	}
	pref.DefaultModel = strings.TrimSpace(pref.DefaultModel)
	seen := map[string]bool{}
	cleanModels := make([]string, 0, len(pref.CustomModels))
	for _, m := range pref.CustomModels {
		m = strings.TrimSpace(m)
		if m != "" && !seen[m] {
			seen[m] = true
			cleanModels = append(cleanModels, m)
		}
	}
	pref.CustomModels = cleanModels

	prefsMu.Lock()
	defer prefsMu.Unlock()
	ensurePrefsLoadedLocked()
	if !pref.Disabled && pref.BinaryPath == "" && pref.PreferredRuntime == "" &&
		pref.DesktopBinaryPath == "" && pref.CLIBinaryPath == "" &&
		len(pref.CustomModels) == 0 && pref.DefaultModel == "" {
		delete(prefsMap, id)
	} else {
		prefsMap[id] = pref
	}
	p := prefsFile
	if p == "" {
		p = defaultPrefsFilePath()
	}
	if p != "" {
		if err := os.MkdirAll(filepath.Dir(p), 0o700); err != nil {
			return pref, err
		}
		raw, err := json.MarshalIndent(prefsMap, "", "  ")
		if err != nil {
			return pref, err
		}
		if err := os.WriteFile(p, raw, 0o600); err != nil {
			return pref, err
		}
	}
	return pref, nil
}

func probeCustomBinaryVersion(path string) string {
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	cmd := procutil.HideWindow(exec.CommandContext(ctx, path, "--version"))
	var outBuf, errBuf bytes.Buffer
	cmd.Stdout = &outBuf
	cmd.Stderr = &errBuf
	_ = cmd.Run()
	return cleanVersionOutput(outBuf.String(), errBuf.String())
}
