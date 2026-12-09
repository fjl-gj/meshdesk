package server

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"runtime"
	"strings"
	"sync"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/procutil"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
)

var (
	installJobMu      sync.Mutex
	installJobRunning = map[string]bool{}
)

func (s *Server) handleLocalProviderEnv(w http.ResponseWriter, r *http.Request) {
	if r.URL.Query().Get("refresh") == "1" {
		provider.ClearBinaryCache()
	}
	writePlainJSON(w, http.StatusOK, provider.DetectHostEnv())
}

func (s *Server) handleLocalProviderRefresh(w http.ResponseWriter, r *http.Request) {
	provider.ClearBinaryCache()
	writePlainJSON(w, http.StatusOK, map[string]any{
		"providers": s.registry.ListInfo(),
		"env":       provider.DetectHostEnv(),
	})
}

func (s *Server) handleLocalProviderUpdates(w http.ResponseWriter, r *http.Request) {
	id := strings.TrimSpace(r.URL.Query().Get("id"))
	ctx, cancel := context.WithTimeout(r.Context(), 15*time.Second)
	defer cancel()
	updates := s.registry.CheckLatestVersions(ctx, id)
	writePlainJSON(w, http.StatusOK, map[string]any{
		"updates":   updates,
		"checkedAt": time.Now().UTC().Format(time.RFC3339),
	})
}

func (s *Server) handleLocalSetRuntimeDir(w http.ResponseWriter, r *http.Request) {
	var body struct {
		RuntimeDir string `json:"runtimeDir"`
	}
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
		writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid json"})
		return
	}
	saved, err := provider.SetRuntimeDir(body.RuntimeDir)
	if err != nil {
		writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}
	writePlainJSON(w, http.StatusOK, map[string]any{
		"ok":         true,
		"runtimeDir": saved,
		"providers":  s.registry.ListInfo(),
		"env":        provider.DetectHostEnv(),
	})
}

func resolveNpmInstallArgs(id string, useCnMirror bool) (string, []string, string, error) {
	provider.RefreshProcessPath()
	spec, ok := provider.LookupInstallSpec(id)
	if !ok || spec.InstallMethod != "npm" || spec.PackageName == "" {
		return "", nil, "", fmt.Errorf("该智能体不支持 CLI 一键安装，请前往官网下载")
	}
	npmBin, err := exec.LookPath("npm.cmd")
	if err != nil {
		npmBin, err = exec.LookPath("npm")
	}
	if err != nil {
		return "", nil, "", fmt.Errorf("未检测到 npm，请先安装 Node.js LTS 后再重试")
	}
	args := []string{"install", "-g", spec.PackageName + "@latest", "--no-audit", "--no-fund", "--loglevel=http"}
	if useCnMirror {
		args = append(args, "--registry=https://registry.npmmirror.com")
	}
	return npmBin, args, spec.PackageName, nil
}

func (s *Server) handleLocalProviderInstall(w http.ResponseWriter, r *http.Request) {
	var body struct {
		ID          string `json:"id"`
		Action      string `json:"action"` // install | upgrade
		UseCnMirror *bool  `json:"useCnMirror"`
	}
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
		writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid json"})
		return
	}
	id := strings.ToLower(strings.TrimSpace(body.ID))
	useMirror := true
	if body.UseCnMirror != nil {
		useMirror = *body.UseCnMirror
	}
	action := strings.ToLower(strings.TrimSpace(body.Action))
	if action == "" {
		action = "install"
	}
	isRuntimeJob := id == "nodejs" || id == "git"
	spec, hasSpec := provider.LookupInstallSpec(id)
	if !isRuntimeJob {
		if action == "install_desktop" {
			if !hasSpec || (spec.DesktopWingetID == "" && spec.DesktopFeedURL == "") {
				writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": "该智能体暂不支持一键安装桌面版，请前往官网下载"})
				return
			}
			if runtime.GOOS != "windows" {
				writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": "桌面版一键安装当前仅支持 Windows，请前往 " + spec.Homepage + " 下载"})
				return
			}
		} else {
			if !hasSpec || (spec.InstallMethod != "npm" && spec.InstallMethod != "script") {
				writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": "该智能体不支持 CLI 一键安装，请前往官网下载"})
				return
			}
			if spec.InstallMethod == "script" && runtime.GOOS != "windows" {
				writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": "当前系统暂请前往 " + spec.Homepage + " 下载安装客户端"})
				return
			}
		}
	}

	installJobMu.Lock()
	if installJobRunning[id] {
		installJobMu.Unlock()
		writePlainJSON(w, http.StatusConflict, map[string]string{"error": "该组件正在安装或升级中，请稍候"})
		return
	}
	installJobRunning[id] = true
	installJobMu.Unlock()
	defer func() {
		installJobMu.Lock()
		delete(installJobRunning, id)
		installJobMu.Unlock()
	}()

	if !isRuntimeJob && (action == "upgrade" || action == "reinstall" || action == "uninstall") {
		s.registry.StopProvider(id)
	}

	w.Header().Set("Content-Type", "text/event-stream; charset=utf-8")
	w.Header().Set("Cache-Control", "no-cache")
	w.Header().Set("Connection", "keep-alive")
	flusher, _ := w.(http.Flusher)
	emit := func(typ string, payload map[string]any) {
		payload["type"] = typ
		b, _ := json.Marshal(payload)
		_, _ = fmt.Fprintf(w, "data: %s\n\n", b)
		if flusher != nil {
			flusher.Flush()
		}
	}
	logLine := func(line string) { emit("log", map[string]any{"text": line}) }

	ctx, cancel := context.WithTimeout(r.Context(), 8*time.Minute)
	defer cancel()

	if id == "nodejs" {
		emit("status", map[string]any{"text": "正在自动配置官方 Node.js LTS 运行环境..."})
		ver, err := provider.InstallManagedNode(ctx, useMirror, logLine)
		if err != nil {
			emit("error", map[string]any{"text": err.Error()})
			return
		}
		emit("done", map[string]any{
			"text":      fmt.Sprintf("Node.js %s 已就绪！", ver),
			"providers": s.registry.ListInfo(),
			"env":       provider.DetectHostEnv(),
		})
		return
	}
	if id == "git" {
		emit("status", map[string]any{"text": "正在配置官方 Git..."})
		if err := provider.InstallManagedGit(ctx, useMirror, logLine); err != nil {
			emit("error", map[string]any{"text": err.Error()})
			return
		}
		emit("done", map[string]any{
			"text":      "Git 已配置完成！",
			"providers": s.registry.ListInfo(),
			"env":       provider.DetectHostEnv(),
		})
		return
	}

	var bin string
	var args []string
	var label string
	var cmd *exec.Cmd

	if action == "install_desktop" && spec.DesktopFeedURL != "" {
		emit("status", map[string]any{"text": fmt.Sprintf("正在从官方源下载并安装 %s 桌面版...", spec.ID)})
		ver, err := provider.InstallDesktopFromFeed(ctx, spec.DesktopFeedURL, logLine)
		provider.ClearBinaryCache()
		if err != nil {
			errPayload := map[string]any{"text": "桌面版安装失败: " + err.Error()}
			if spec.Homepage != "" {
				errPayload["fallbackUrl"] = spec.Homepage
			}
			emit("error", errPayload)
			return
		}
		emit("done", map[string]any{
			"text":      fmt.Sprintf("%s 桌面版 v%s 安装完成！", spec.ID, ver),
			"providers": s.registry.ListInfo(),
			"env":       provider.DetectHostEnv(),
		})
		return
	}

	if action == "install_desktop" {
		wingetBin, err := exec.LookPath("winget.exe")
		if err != nil {
			wingetBin, err = exec.LookPath("winget")
		}
		if err != nil {
			emit("error", map[string]any{
				"text":        "当前系统未检测到 Windows 包管理器 (winget)，请点击下方按钮前往官网下载桌面版安装包",
				"fallbackUrl": spec.Homepage,
			})
			return
		}
		label = spec.DesktopWingetID
		bin = wingetBin
		args = []string{"install", "--id", spec.DesktopWingetID, "-e", "--accept-package-agreements", "--accept-source-agreements"}
		emit("status", map[string]any{"text": fmt.Sprintf("正在通过微软官方包管理器 (winget) 安装 %s 桌面版...", label)})
		emit("log", map[string]any{"text": "$ winget " + strings.Join(args, " ")})
		cmd = procutil.HideWindow(exec.CommandContext(ctx, bin, args...))
	} else if action == "uninstall" {
		if spec.InstallMethod != "npm" || spec.PackageName == "" {
			emit("error", map[string]any{"text": "该软件由系统或独立安装程序管理，请在系统「应用和功能」中卸载"})
			return
		}
		provider.RefreshProcessPath()
		npmBin, err := exec.LookPath("npm.cmd")
		if err != nil {
			npmBin, err = exec.LookPath("npm")
		}
		if err != nil {
			emit("error", map[string]any{"text": "未检测到 npm，无法执行 CLI 卸载"})
			return
		}
		label = spec.PackageName
		bin = npmBin
		args = []string{"uninstall", "-g", spec.PackageName, "--loglevel=http"}
		emit("status", map[string]any{"text": fmt.Sprintf("正在卸载 %s ...", label)})
		emit("log", map[string]any{"text": "$ " + bin + " " + strings.Join(args, " ")})
		cmd = procutil.HideWindow(exec.CommandContext(ctx, bin, args...))
		npmPrefix := provider.ManagedNpmPrefix()
		_ = os.MkdirAll(npmPrefix, 0o755)
		cmd.Env = append(os.Environ(), "NPM_CONFIG_PREFIX="+npmPrefix)
	} else if spec.InstallMethod == "script" && id == "antigravity" {
		ps, err := exec.LookPath("powershell.exe")
		if err != nil {
			emit("error", map[string]any{"text": "未找到 PowerShell，请前往 https://antigravity.google 下载安装"})
			return
		}
		label = "Antigravity CLI (agy)"
		bin = ps
		args = []string{"-NoProfile", "-ExecutionPolicy", "Bypass", "-Command", "irm https://antigravity.google/cli/install.ps1 | iex"}
		emit("status", map[string]any{"text": "正在通过官方脚本安装 Antigravity CLI (agy)..."})
		emit("log", map[string]any{"text": "$ irm https://antigravity.google/cli/install.ps1 | iex"})
		cmd = procutil.HideWindow(exec.CommandContext(ctx, bin, args...))
	} else {
		// Auto-bootstrap managed Node.js + npm seamlessly when missing on host.
		var err error
		bin, args, label, err = resolveNpmInstallArgs(id, useMirror)
		if err != nil {
			emit("status", map[string]any{"text": "[1/2] 未检测到 Node.js/npm，先自动配置内置官方 Node.js LTS..."})
			if _, nerr := provider.InstallManagedNode(ctx, useMirror, logLine); nerr != nil {
				emit("error", map[string]any{"text": "自动配置 Node.js 失败: " + nerr.Error()})
				return
			}
			bin, args, label, err = resolveNpmInstallArgs(id, useMirror)
			if err != nil {
				emit("error", map[string]any{"text": err.Error()})
				return
			}
			emit("status", map[string]any{"text": fmt.Sprintf("[2/2] Node.js 已就绪，正在安装 %s ...", label)})
		} else if action == "reinstall" {
			args = append(args, "--force")
			emit("status", map[string]any{"text": fmt.Sprintf("正在覆盖重装 %s ...", label)})
		} else {
			emit("status", map[string]any{"text": fmt.Sprintf("正在下载并安装 %s ...", label)})
		}
		emit("log", map[string]any{"text": "$ " + bin + " " + strings.Join(args, " ")})
		cmd = procutil.HideWindow(exec.CommandContext(ctx, bin, args...))
		npmPrefix := provider.ManagedNpmPrefix()
		_ = os.MkdirAll(npmPrefix, 0o755)
		cmd.Env = append(os.Environ(), "NPM_CONFIG_PREFIX="+npmPrefix)
	}
	pr, pw := io.Pipe()
	cmd.Stdout = pw
	cmd.Stderr = pw

	if err := cmd.Start(); err != nil {
		_ = pw.Close()
		_ = pr.Close()
		emit("error", map[string]any{"text": "启动安装进程失败: " + err.Error()})
		return
	}

	doneRead := make(chan struct{})
	go func() {
		defer close(doneRead)
		sc := bufio.NewScanner(pr)
		sc.Buffer(make([]byte, 0, 16*1024), 512*1024)
		for sc.Scan() {
			line := strings.TrimRight(sc.Text(), "\r\n")
			if strings.TrimSpace(line) != "" {
				emit("log", map[string]any{"text": line})
			}
		}
	}()

	waitErr := cmd.Wait()
	_ = pw.Close()
	<-doneRead
	_ = pr.Close()

	provider.ClearBinaryCache()
	if waitErr != nil {
		failVerb := "安装"
		if action == "uninstall" {
			failVerb = "卸载"
		} else if action == "reinstall" {
			failVerb = "重装"
		} else if action == "install_desktop" {
			failVerb = "桌面版安装"
		}
		errPayload := map[string]any{"text": failVerb + "失败: " + waitErr.Error()}
		if action == "install_desktop" && spec.Homepage != "" {
			errPayload["fallbackUrl"] = spec.Homepage
		}
		emit("error", errPayload)
		return
	}
	if action == "uninstall" {
		stillInstalled := false
		for _, info := range s.registry.ListInfo() {
			if info.ID == id && info.Available {
				stillInstalled = true
				break
			}
		}
		if stillInstalled {
			emit("status", map[string]any{"text": fmt.Sprintf("检测到系统全局副本，继续卸载 %s ...", label)})
			sysArgs := []string{"uninstall", "-g", spec.PackageName, "--loglevel=http"}
			emit("log", map[string]any{"text": "$ " + bin + " " + strings.Join(sysArgs, " ") + " (global)"})
			sysCmd := procutil.HideWindow(exec.CommandContext(ctx, bin, sysArgs...))
			var envNoPrefix []string
			for _, kv := range os.Environ() {
				if !strings.HasPrefix(strings.ToUpper(kv), "NPM_CONFIG_PREFIX=") {
					envNoPrefix = append(envNoPrefix, kv)
				}
			}
			sysCmd.Env = envNoPrefix
			if out, serr := sysCmd.CombinedOutput(); len(out) > 0 || serr != nil {
				for _, ln := range strings.Split(strings.TrimSpace(string(out)), "\n") {
					if t := strings.TrimSpace(ln); t != "" {
						emit("log", map[string]any{"text": t})
					}
				}
			}
			provider.ClearBinaryCache()
		}
	}
	freshProviders := s.registry.ListInfo()
	doneMsg := fmt.Sprintf("%s 安装/升级完成！", label)
	if action == "install_desktop" {
		doneMsg = fmt.Sprintf("%s 桌面版安装完成！", label)
	} else if action == "uninstall" {
		remained := false
		for _, info := range freshProviders {
			if info.ID == id && info.Available {
				remained = true
				break
			}
		}
		if remained {
			doneMsg = fmt.Sprintf("%s 已从 npm 目录卸载，但检测到独立安装副本，请在系统应用管理中移除", label)
		} else {
			doneMsg = fmt.Sprintf("%s 已彻底卸载！", label)
		}
	} else if action == "reinstall" {
		doneMsg = fmt.Sprintf("%s 已覆盖重装完成！", label)
	}
	emit("done", map[string]any{
		"text":      doneMsg,
		"providers": freshProviders,
		"env":       provider.DetectHostEnv(),
	})
}
