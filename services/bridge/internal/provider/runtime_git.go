package provider

import (
	"bufio"
	"context"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/procutil"
)

// InstallManagedGit installs Git using platform-native official mechanisms:
// - Windows: winget silent install -> fallback to official MinGit portable zip into runtimeDir/git
// - macOS: brew install git -> fallback to Apple xcode-select --install prompt
// - Linux: clear distro package-manager command hint (no sudo prompt hang)
func InstallManagedGit(ctx context.Context, useCnMirror bool, onLog func(string)) error {
	logf := func(msg string) {
		if onLog != nil {
			onLog(msg)
		}
	}
	switch runtime.GOOS {
	case "windows":
		if winget, err := exec.LookPath("winget.exe"); err == nil {
			logf("检测到 winget，正在静默安装官方 Git for Windows...")
			cmd := procutil.HideWindow(exec.CommandContext(ctx, winget,
				"install", "--id", "Git.Git", "-e", "--silent",
				"--accept-package-agreements", "--accept-source-agreements",
			))
			if err := streamExecLines(cmd, logf); err == nil {
				ClearBinaryCache()
				if p, _ := detectBinary("git.exe", "git"); p != "" {
					logf("Git 安装完成：" + p)
					return nil
				}
			}
			logf("winget 安装未完成，自动切换官方便携 MinGit 免安装模式...")
		}
		return installPortableMinGit(ctx, useCnMirror, logf)
	case "darwin":
		if brew, err := exec.LookPath("brew"); err == nil {
			logf("正在通过 Homebrew 安装 Git...")
			cmd := exec.CommandContext(ctx, brew, "install", "git")
			if err := streamExecLines(cmd, logf); err != nil {
				return fmt.Errorf("Homebrew 安装 Git 失败: %w", err)
			}
			ClearBinaryCache()
			return nil
		}
		_ = exec.Command("xcode-select", "--install").Start()
		return fmt.Errorf("已触发苹果官方 Command Line Tools 安装弹窗，请在系统弹窗中点击「安装」，完成后回到此页点「刷新」")
	default:
		return fmt.Errorf("Linux 请在终端执行对应发行版命令安装 Git：sudo apt install -y git（或 dnf / pacman），安装后点「刷新」即可")
	}
}

func installPortableMinGit(ctx context.Context, useCnMirror bool, logf func(string)) error {
	baseDir := GetRuntimeDir()
	if _, err := SetRuntimeDir(baseDir); err != nil {
		return err
	}
	arch := "64-bit"
	if runtime.GOARCH == "arm64" {
		arch = "arm64"
	}
	const ver = "2.47.1"
	file := fmt.Sprintf("MinGit-%s-%s.zip", ver, arch)
	urls := []string{
		fmt.Sprintf("https://npmmirror.com/mirrors/git-for-windows/v%s.windows.1/%s", ver, file),
		fmt.Sprintf("https://github.com/git-for-windows/git/releases/download/v%s.windows.1/%s", ver, file),
	}
	if !useCnMirror {
		urls[0], urls[1] = urls[1], urls[0]
	}

	tmpDir := filepath.Join(baseDir, ".tmp")
	_ = os.MkdirAll(tmpDir, 0o755)
	partPath := filepath.Join(tmpDir, file+".part")
	stageDir := filepath.Join(baseDir, "git.staging")
	finalDir := filepath.Join(baseDir, "git")
	defer func() {
		_ = os.Remove(partPath)
		_ = os.RemoveAll(stageDir)
	}()

	var dlErr error
	for _, u := range urls {
		logf("正在下载官方便携版 MinGit：" + file)
		if _, err := downloadWithProgress(ctx, u, partPath, logf); err == nil {
			dlErr = nil
			break
		} else {
			dlErr = err
			logf("当前下载源不可达，切换备用源...")
		}
	}
	if dlErr != nil {
		return fmt.Errorf("下载便携版 MinGit 失败（可前往 git-scm.com 手动安装）: %w", dlErr)
	}
	logf("正在解压 MinGit 至 " + finalDir)
	_ = os.RemoveAll(stageDir)
	if err := extractZipStripTop(partPath, stageDir, false); err != nil {
		return err
	}
	gitExe := filepath.Join(stageDir, "cmd", "git.exe")
	vCtx, cancel := context.WithTimeout(ctx, 10*time.Second)
	out, err := procutil.HideWindow(exec.CommandContext(vCtx, gitExe, "--version")).CombinedOutput()
	cancel()
	if err != nil {
		return fmt.Errorf("MinGit 已解压但无法执行，请检查安全软件拦截: %w", err)
	}
	backupDir := filepath.Join(baseDir, "git.old")
	_ = os.RemoveAll(backupDir)
	if _, err := os.Stat(finalDir); err == nil {
		_ = os.Rename(finalDir, backupDir)
	}
	if err := os.Rename(stageDir, finalDir); err != nil {
		_ = os.Rename(backupDir, finalDir)
		return err
	}
	_ = os.RemoveAll(backupDir)
	ClearBinaryCache()
	logf("内置便携 Git 已就绪：" + strings.TrimSpace(string(out)))
	return nil
}

func streamExecLines(cmd *exec.Cmd, logf func(string)) error {
	pr, pw := io.Pipe()
	cmd.Stdout = pw
	cmd.Stderr = pw
	if err := cmd.Start(); err != nil {
		_ = pw.Close()
		_ = pr.Close()
		return err
	}
	done := make(chan struct{})
	go func() {
		defer close(done)
		sc := bufio.NewScanner(pr)
		for sc.Scan() {
			if t := strings.TrimSpace(sc.Text()); t != "" {
				logf(t)
			}
		}
	}()
	err := cmd.Wait()
	_ = pw.Close()
	<-done
	_ = pr.Close()
	return err
}
