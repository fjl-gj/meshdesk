package provider

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/procutil"
)

func nodeArchiveSpec(goos, goarch string) (platform, ext string, err error) {
	arch := goarch
	if arch == "amd64" {
		arch = "x64"
	}
	if arch != "x64" && arch != "arm64" {
		return "", "", fmt.Errorf("暂不支持当前 CPU 架构 (%s/%s)，请前往 https://nodejs.org 手动下载", goos, goarch)
	}
	switch goos {
	case "windows":
		return "win-" + arch, "zip", nil
	case "darwin":
		return "darwin-" + arch, "tar.gz", nil
	case "linux":
		return "linux-" + arch, "tar.gz", nil
	default:
		return "", "", fmt.Errorf("暂不支持自动安装当前系统 (%s)", goos)
	}
}

func resolveNodeMirrorBases(useCnMirror bool) []string {
	if useCnMirror {
		return []string{"https://npmmirror.com/mirrors/node", "https://nodejs.org/dist"}
	}
	return []string{"https://nodejs.org/dist", "https://npmmirror.com/mirrors/node"}
}

func fetchLatestNodeLTS(ctx context.Context, base string) (string, error) {
	c := &http.Client{Timeout: 12 * time.Second}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, base+"/index.json", nil)
	if err != nil {
		return "", err
	}
	resp, err := c.Do(req)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return "", fmt.Errorf("HTTP %d", resp.StatusCode)
	}
	var list []struct {
		Version string `json:"version"`
		LTS     any    `json:"lts"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&list); err != nil {
		return "", err
	}
	for _, it := range list {
		if s, ok := it.LTS.(string); ok && s != "" && strings.HasPrefix(it.Version, "v22.") {
			return it.Version, nil
		}
	}
	for _, it := range list {
		if s, ok := it.LTS.(string); ok && s != "" {
			return it.Version, nil
		}
	}
	return "", fmt.Errorf("no LTS version found")
}

func fetchExpectedSHA256(ctx context.Context, base, ver, filename string) string {
	c := &http.Client{Timeout: 12 * time.Second}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, fmt.Sprintf("%s/%s/SHASUMS256.txt", base, ver), nil)
	if err != nil {
		return ""
	}
	resp, err := c.Do(req)
	if err != nil {
		return ""
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return ""
	}
	raw, _ := io.ReadAll(io.LimitReader(resp.Body, 256*1024))
	for _, line := range strings.Split(string(raw), "\n") {
		fields := strings.Fields(line)
		if len(fields) >= 2 && fields[1] == filename {
			return strings.ToLower(fields[0])
		}
	}
	return ""
}

func downloadWithProgress(ctx context.Context, url, partPath string, onLog func(string)) (string, error) {
	c := &http.Client{Timeout: 5 * time.Minute}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return "", err
	}
	resp, err := c.Do(req)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return "", fmt.Errorf("下载失败 (HTTP %d)", resp.StatusCode)
	}
	f, err := os.Create(partPath)
	if err != nil {
		return "", fmt.Errorf("无法写入临时文件，请检查安装目录权限或磁盘空间: %w", err)
	}
	h := sha256.New()
	buf := make([]byte, 64*1024)
	var done int64
	total := resp.ContentLength
	lastPct := -10
	for {
		n, rerr := resp.Body.Read(buf)
		if n > 0 {
			if _, werr := f.Write(buf[:n]); werr != nil {
				f.Close()
				return "", fmt.Errorf("写入磁盘失败（磁盘空间可能不足）: %w", werr)
			}
			_, _ = h.Write(buf[:n])
			done += int64(n)
			if total > 0 && onLog != nil {
				pct := int(done * 100 / total)
				if pct >= lastPct+15 || pct == 100 {
					lastPct = pct
					onLog(fmt.Sprintf("下载中 %d%% (%.1f / %.1f MB)", pct, float64(done)/(1024*1024), float64(total)/(1024*1024)))
				}
			}
		}
		if rerr == io.EOF {
			break
		}
		if rerr != nil {
			f.Close()
			return "", fmt.Errorf("下载中断（网络不稳定或代理断开）: %w", rerr)
		}
	}
	if err := f.Close(); err != nil {
		return "", err
	}
	return hex.EncodeToString(h.Sum(nil)), nil
}

// InstallManagedNode downloads, SHA256-verifies, extracts, and atomically activates official Node.js LTS.
func InstallManagedNode(ctx context.Context, useCnMirror bool, onLog func(string)) (string, error) {
	logf := func(msg string) {
		if onLog != nil {
			onLog(msg)
		}
	}
	plat, ext, err := nodeArchiveSpec(runtime.GOOS, runtime.GOARCH)
	if err != nil {
		return "", err
	}
	baseDir := GetRuntimeDir()
	if _, err := SetRuntimeDir(baseDir); err != nil {
		return "", fmt.Errorf("安装目录不可写，请先更改运行目录: %w", err)
	}
	tmpDir := filepath.Join(baseDir, ".tmp")
	_ = os.MkdirAll(tmpDir, 0o755)

	var chosenBase, ver string
	var lastErr error
	for _, b := range resolveNodeMirrorBases(useCnMirror) {
		logf("正在查询官方 Node.js LTS 版本：" + b)
		v, err := fetchLatestNodeLTS(ctx, b)
		if err == nil && v != "" {
			chosenBase, ver = b, v
			break
		}
		lastErr = err
		logf("源不可达，自动切换备用源...")
	}
	if ver == "" {
		return "", fmt.Errorf("无法获取 Node.js 官方版本列表（请检查网络/代理或手动前往 nodejs.org 安装）: %v", lastErr)
	}

	filename := fmt.Sprintf("node-%s-%s.%s", ver, plat, ext)
	partPath := filepath.Join(tmpDir, filename+".part")
	stageDir := filepath.Join(baseDir, "node.staging")
	finalDir := filepath.Join(baseDir, "node")
	defer func() {
		_ = os.Remove(partPath)
		_ = os.RemoveAll(stageDir)
	}()

	expectedSHA := fetchExpectedSHA256(ctx, chosenBase, ver, filename)
	dlURL := fmt.Sprintf("%s/%s/%s", chosenBase, ver, filename)
	logf("正在下载官方包：" + filename)
	gotSHA, err := downloadWithProgress(ctx, dlURL, partPath, onLog)
	if err != nil {
		return "", err
	}
	if expectedSHA != "" && !strings.EqualFold(gotSHA, expectedSHA) {
		return "", fmt.Errorf("安装包 SHA-256 校验未通过（可能下载不完整或被劫持），已自动清理，请重试")
	}
	logf("校验通过，正在解压至 " + baseDir)
	_ = os.RemoveAll(stageDir)
	if ext == "zip" {
		err = extractZipStripTop(partPath, stageDir, true)
	} else {
		err = extractTarGzStripTop(partPath, stageDir)
	}
	if err != nil {
		return "", err
	}

	nodeBin := filepath.Join(stageDir, "bin", "node")
	if runtime.GOOS == "windows" {
		nodeBin = filepath.Join(stageDir, "node.exe")
	}
	vCtx, cancel := context.WithTimeout(ctx, 10*time.Second)
	out, verr := procutil.HideWindow(exec.CommandContext(vCtx, nodeBin, "-v")).CombinedOutput()
	cancel()
	if verr != nil {
		return "", fmt.Errorf("Node.js 已解压但无法执行（可能被安全软件拦截），请放行 %s 或手动安装: %w", nodeBin, verr)
	}
	verifiedVer := strings.TrimSpace(string(out))

	backupDir := filepath.Join(baseDir, "node.old")
	_ = os.RemoveAll(backupDir)
	if _, err := os.Stat(finalDir); err == nil {
		_ = os.Rename(finalDir, backupDir)
	}
	if err := os.Rename(stageDir, finalDir); err != nil {
		_ = os.Rename(backupDir, finalDir)
		return "", fmt.Errorf("激活 Node.js 目录失败（请关闭占用中的终端后重试）: %w", err)
	}
	_ = os.RemoveAll(backupDir)
	_ = os.MkdirAll(ManagedNpmPrefix(), 0o755)
	ClearBinaryCache()
	logf(fmt.Sprintf("内置 Node.js %s 已就绪（路径：%s）", verifiedVer, finalDir))
	return verifiedVer, nil
}
