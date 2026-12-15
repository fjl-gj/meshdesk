package provider

import (
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/procutil"
)

// WorkBuddyProvider integrates Tencent WorkBuddy / CodeBuddy Code CLI via
// standard Agent Client Protocol (codebuddy --acp).
type WorkBuddyProvider struct{}

func NewWorkBuddyProvider() *WorkBuddyProvider { return &WorkBuddyProvider{} }

func (w *WorkBuddyProvider) ID() string { return "workbuddy" }

func (w *WorkBuddyProvider) detectCommand() (string, []string, string) {
	if p, v := detectBinary("codebuddy", "codebuddy.cmd", "codebuddy.exe", "workbuddy", "workbuddy.cmd"); p != "" {
		return p, nil, v
	}
	var cands []string
	home, _ := os.UserHomeDir()
	if runtime.GOOS == "windows" {
		appData := os.Getenv("APPDATA")
		cands = append(cands,
			filepath.Join(appData, "npm", "codebuddy.cmd"),
			filepath.Join(appData, "npm", "codebuddy.exe"),
			filepath.Join(home, ".workbuddy", "binaries", "node", "versions", "current", "codebuddy.cmd"),
		)
	} else {
		cands = append(cands,
			filepath.Join(home, ".npm-global", "bin", "codebuddy"),
			filepath.Join(home, ".local", "bin", "codebuddy"),
			"/opt/homebrew/bin/codebuddy",
			"/usr/local/bin/codebuddy",
		)
	}
	for _, p := range cands {
		if p != "" {
			if _, err := os.Stat(p); err == nil {
				if bin, ver := detectBinary(p); bin != "" {
					return bin, nil, ver
				}
				return p, nil, ""
			}
		}
	}
	if runtime.GOOS == "windows" {
		if nodeBin, err := exec.LookPath("node"); err == nil && nodeBin != "" {
			localApp := os.Getenv("LOCALAPPDATA")
			rel := filepath.Join("resources", "app.asar.unpacked", "cli", "dist", "codebuddy-lite-wb.mjs")
			mjsCands := []string{
				filepath.Join(`D:\app_install\Tencent\WorkBuddyAI`, rel),
				filepath.Join(`D:\Program Files\Tencent\WorkBuddyAI`, rel),
				filepath.Join(`C:\Program Files\Tencent\WorkBuddyAI`, rel),
				filepath.Join(`C:\Program Files\Tencent\WorkBuddy`, rel),
				filepath.Join(`C:\Program Files\WorkBuddy`, rel),
				filepath.Join(localApp, "Programs", "WorkBuddyAI", rel),
				filepath.Join(localApp, "Programs", "WorkBuddy", rel),
				filepath.Join(localApp, "Programs", "Tencent", "WorkBuddyAI", rel),
				filepath.Join(localApp, "WorkBuddy", rel),
			}
			for _, mjs := range mjsCands {
				if _, err := os.Stat(mjs); err == nil {
					cacheKey := "wb_mjs|" + nodeBin + "|" + mjs
					binCacheMu.RLock()
					e, hit := binCache[cacheKey]
					binCacheMu.RUnlock()
					if hit && time.Since(e.checkedAt) < binCacheTTL {
						return nodeBin, []string{mjs}, e.ver
					}
					ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
					out, _ := procutil.HideWindow(exec.CommandContext(ctx, nodeBin, mjs, "--version")).CombinedOutput()
					cancel()
					ver := strings.TrimSpace(strings.Split(string(out), "\n")[0])
					binCacheMu.Lock()
					binCache[cacheKey] = binCacheEntry{path: mjs, ver: ver, checkedAt: time.Now()}
					binCacheMu.Unlock()
					return nodeBin, []string{mjs}, ver
				}
			}
		}
	}
	return "", nil, ""
}

func (w *WorkBuddyProvider) ACPClient() (*agyACPClient, error) {
	bin, extra, _ := w.detectCommand()
	if bin == "" {
		return nil, fmt.Errorf("未检测到 codebuddy / workbuddy CLI，请先安装: npm i -g @tencent-ai/codebuddy-code")
	}
	args := append(append([]string(nil), extra...), "--acp")
	return getACPClient(acpClientSpec{
		Key:            "workbuddy|" + bin + "|" + strings.Join(extra, "|"),
		ProviderID:     "workbuddy",
		DisplayName:    "WorkBuddy",
		Bin:            bin,
		Args:           args,
		EffortConfigID: "reasoning_effort",
	}), nil
}

func (w *WorkBuddyProvider) Info() ProviderInfo {
	bin, extra, ver := w.detectCommand()
	dispPath := bin
	if len(extra) > 0 {
		dispPath = extra[0]
	}
	return ProviderInfo{
		ID:          "workbuddy",
		Name:        "WorkBuddy (CodeBuddy)",
		Available:   bin != "",
		Protocol:    "stream-json",
		BinaryPath:  dispPath,
		Version:     ver,
		Description: "腾讯 WorkBuddy / CodeBuddy CLI（stream-json 流式对话 + ~/.workbuddy 历史会话）",
		Models: []ModelOption{
			{ID: "default-model", Name: "WorkBuddy Default"},
			{ID: "balanced-model", Name: "Balanced Model"},
			{ID: "primary-model", Name: "Primary Model"},
			{ID: "deep-model", Name: "Deep Model"},
			{ID: "fast-model", Name: "Fast Model"},
		},
	}
}

func (w *WorkBuddyProvider) RunTurn(
	ctx context.Context,
	req TurnRequest,
	emit func(StreamEvent),
) (TurnResult, error) {
	bin, extra, _ := w.detectCommand()
	if bin == "" {
		return TurnResult{}, fmt.Errorf("未检测到 codebuddy / workbuddy CLI，请安装 WorkBuddy 桌面端或运行: npm i -g @tencent-ai/codebuddy-code")
	}
	return runWorkBuddyStreamTurn(ctx, bin, extra, req, emit)
}
