package provider

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
)

type runtimeConfigFile struct {
	RuntimeDir string `json:"runtimeDir"`
}

var (
	runtimeDirMu     sync.RWMutex
	runtimeDirCached string
)

func runtimeConfigPath() string {
	home, _ := os.UserHomeDir()
	if home == "" {
		return ""
	}
	return filepath.Join(home, ".meshdesk", "runtime_config.json")
}

// DefaultRuntimeDir prefers a portable "runtime" folder alongside the MeshDesk executable
// when writable and outside system/temp paths; otherwise falls back to user app-data.
func DefaultRuntimeDir() string {
	if exe, err := os.Executable(); err == nil && exe != "" {
		exeDir := filepath.Dir(exe)
		low := strings.ToLower(filepath.Clean(exeDir))
		tmpLow := strings.ToLower(filepath.Clean(os.TempDir()))
		isSystemOrTemp := strings.HasPrefix(low, tmpLow) ||
			strings.Contains(low, `\program files`) ||
			strings.Contains(low, `\windows\`) ||
			strings.HasPrefix(low, "/usr/") ||
			strings.HasPrefix(low, "/applications/") ||
			strings.Contains(low, ".app/contents/")
		if !isSystemOrTemp {
			cand := filepath.Join(exeDir, "runtime")
			if st, err := os.Stat(exeDir); err == nil && st.IsDir() {
				return cand
			}
		}
	}
	if runtime.GOOS == "windows" {
		if la := strings.TrimSpace(os.Getenv("LOCALAPPDATA")); la != "" {
			return filepath.Join(la, "MeshDesk", "runtime")
		}
	}
	home, _ := os.UserHomeDir()
	return filepath.Join(home, ".meshdesk", "runtime")
}

// GetRuntimeDir returns the active custom or default runtime directory.
func GetRuntimeDir() string {
	runtimeDirMu.RLock()
	if runtimeDirCached != "" {
		d := runtimeDirCached
		runtimeDirMu.RUnlock()
		return d
	}
	runtimeDirMu.RUnlock()

	dir := DefaultRuntimeDir()
	if cfgPath := runtimeConfigPath(); cfgPath != "" {
		if raw, err := os.ReadFile(cfgPath); err == nil {
			var cfg runtimeConfigFile
			if json.Unmarshal(raw, &cfg) == nil && strings.TrimSpace(cfg.RuntimeDir) != "" {
				dir = filepath.Clean(strings.TrimSpace(cfg.RuntimeDir))
			}
		}
	}
	runtimeDirMu.Lock()
	runtimeDirCached = dir
	runtimeDirMu.Unlock()
	return dir
}

// SetRuntimeDir validates write access and persists the user-selected runtime directory.
func SetRuntimeDir(raw string) (string, error) {
	dir := strings.TrimSpace(raw)
	if dir == "" {
		dir = DefaultRuntimeDir()
	}
	abs, err := filepath.Abs(dir)
	if err != nil {
		return "", fmt.Errorf("无效的安装目录路径: %w", err)
	}
	if err := os.MkdirAll(abs, 0o755); err != nil {
		return "", fmt.Errorf("无法创建或写入目录 (%s): %w", abs, err)
	}
	probe := filepath.Join(abs, ".meshdesk-write-test")
	if err := os.WriteFile(probe, []byte("ok"), 0o600); err != nil {
		return "", fmt.Errorf("目录没有写权限 (%s): %w", abs, err)
	}
	_ = os.Remove(probe)

	if cfgPath := runtimeConfigPath(); cfgPath != "" {
		_ = os.MkdirAll(filepath.Dir(cfgPath), 0o700)
		b, _ := json.MarshalIndent(runtimeConfigFile{RuntimeDir: abs}, "", "  ")
		if err := os.WriteFile(cfgPath, b, 0o600); err != nil {
			return "", fmt.Errorf("保存运行目录配置失败: %w", err)
		}
	}
	runtimeDirMu.Lock()
	runtimeDirCached = abs
	runtimeDirMu.Unlock()
	ClearBinaryCache()
	return abs, nil
}

// ManagedRuntimeDirs returns existing bin directories inside the managed runtime root.
func ManagedRuntimeDirs(base string) []string {
	if base == "" {
		return nil
	}
	var cands []string
	if runtime.GOOS == "windows" {
		cands = []string{
			filepath.Join(base, "npm-global"),
			filepath.Join(base, "node"),
			filepath.Join(base, "git", "cmd"),
		}
	} else {
		cands = []string{
			filepath.Join(base, "npm-global", "bin"),
			filepath.Join(base, "node", "bin"),
			filepath.Join(base, "git", "bin"),
		}
	}
	out := make([]string, 0, len(cands))
	for _, c := range cands {
		if st, err := os.Stat(c); err == nil && st.IsDir() {
			out = append(out, c)
		}
	}
	return out
}

// ManagedNpmPrefix returns the isolated npm global prefix inside the managed runtime root.
func ManagedNpmPrefix() string {
	return filepath.Join(GetRuntimeDir(), "npm-global")
}
