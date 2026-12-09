package provider

import (
	"context"
	"crypto/sha512"
	"encoding/base64"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/procutil"
)

type electronFeedMeta struct {
	Version string
	URL     string
	SHA512  string
}

func leadingSpaces(s string) int {
	n := 0
	for n < len(s) && (s[n] == ' ' || s[n] == '\t') {
		n++
	}
	return n
}

// parseElectronUpdaterFeed parses generic electron-updater YAML (e.g. stable.yml),
// including folded scalar blocks (`>-`).
func parseElectronUpdaterFeed(raw, feedURL string) (electronFeedMeta, error) {
	var meta electronFeedMeta
	lines := strings.Split(strings.ReplaceAll(raw, "\r\n", "\n"), "\n")
	for i := 0; i < len(lines); i++ {
		rawLine := lines[i]
		trimmed := strings.TrimSpace(rawLine)
		if trimmed == "" || strings.HasPrefix(trimmed, "#") {
			continue
		}
		baseIndent := leadingSpaces(rawLine)
		if strings.HasPrefix(trimmed, "- ") {
			trimmed = strings.TrimSpace(strings.TrimPrefix(trimmed, "- "))
			baseIndent += 2
		}
		k, v, ok := strings.Cut(trimmed, ":")
		if !ok {
			continue
		}
		key := strings.ToLower(strings.TrimSpace(k))
		val := strings.TrimSpace(v)
		if val == ">-" || val == ">" || val == "|-" || val == "|" {
			var parts []string
			for i+1 < len(lines) {
				next := lines[i+1]
				if strings.TrimSpace(next) == "" {
					i++
					continue
				}
				if leadingSpaces(next) > baseIndent {
					i++
					parts = append(parts, strings.TrimSpace(next))
				} else {
					break
				}
			}
			val = strings.Join(parts, "")
		}
		val = strings.Trim(val, `"'`)
		switch key {
		case "version":
			if meta.Version == "" {
				meta.Version = val
			}
		case "url", "path":
			if meta.URL == "" && val != "" {
				meta.URL = val
			}
		case "sha512":
			if meta.SHA512 == "" && val != "" {
				meta.SHA512 = val
			}
		}
	}
	if meta.URL == "" {
		return meta, fmt.Errorf("官方更新源中未找到安装包下载地址")
	}
	if !strings.HasPrefix(strings.ToLower(meta.URL), "https://") {
		base, err := url.Parse(feedURL)
		if err != nil {
			return meta, fmt.Errorf("无效的官方源地址")
		}
		rel, err := url.Parse(meta.URL)
		if err != nil {
			return meta, fmt.Errorf("无效的安装包相对路径")
		}
		meta.URL = base.ResolveReference(rel).String()
	}
	if !strings.HasPrefix(strings.ToLower(meta.URL), "https://") {
		return meta, fmt.Errorf("拒绝非 HTTPS 下载地址: %s", meta.URL)
	}
	return meta, nil
}

// InstallDesktopFromFeed downloads the latest official Windows installer listed in
// an electron-updater feed, verifies its SHA-512 digest, and runs a silent NSIS install.
func InstallDesktopFromFeed(ctx context.Context, feedURL string, logLine func(string)) (string, error) {
	if logLine == nil {
		logLine = func(string) {}
	}
	client := &http.Client{Timeout: 8 * time.Minute}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, feedURL, nil)
	if err != nil {
		return "", err
	}
	req.Header.Set("User-Agent", "MeshDesk-Desktop-Installer/1.0")
	logLine("正在读取官方最新安装包清单: " + feedURL)
	resp, err := client.Do(req)
	if err != nil {
		return "", fmt.Errorf("无法连接官方源: %w", err)
	}
	rawBytes, rerr := io.ReadAll(io.LimitReader(resp.Body, 256*1024))
	_ = resp.Body.Close()
	if rerr != nil {
		return "", rerr
	}
	if resp.StatusCode != http.StatusOK {
		return "", fmt.Errorf("官方源返回 HTTP %d", resp.StatusCode)
	}
	meta, err := parseElectronUpdaterFeed(string(rawBytes), feedURL)
	if err != nil {
		return "", err
	}
	verLabel := meta.Version
	if verLabel == "" {
		verLabel = "latest"
	}
	logLine(fmt.Sprintf("已解析官方版本 v%s，开始高速下载安装包...", verLabel))
	logLine("URL: " + meta.URL)

	tmpDir := filepath.Join(os.TempDir(), "meshdesk-installers")
	if err := os.MkdirAll(tmpDir, 0o755); err != nil {
		return "", err
	}
	fileName := filepath.Base(meta.URL)
	if !strings.HasSuffix(strings.ToLower(fileName), ".exe") {
		fileName = "meshdesk-desktop-setup.exe"
	}
	dst := filepath.Join(tmpDir, fileName)
	defer os.Remove(dst)

	dreq, err := http.NewRequestWithContext(ctx, http.MethodGet, meta.URL, nil)
	if err != nil {
		return "", err
	}
	dreq.Header.Set("User-Agent", "MeshDesk-Desktop-Installer/1.0")
	dresp, err := client.Do(dreq)
	if err != nil {
		return "", fmt.Errorf("下载安装包失败: %w", err)
	}
	defer dresp.Body.Close()
	if dresp.StatusCode != http.StatusOK {
		return "", fmt.Errorf("安装包下载失败 (HTTP %d)", dresp.StatusCode)
	}

	f, err := os.Create(dst)
	if err != nil {
		return "", err
	}
	h := sha512.New()
	buf := make([]byte, 64*1024)
	var written int64
	total := dresp.ContentLength
	lastPct := -10
	for {
		n, err := dresp.Body.Read(buf)
		if n > 0 {
			if _, werr := f.Write(buf[:n]); werr != nil {
				_ = f.Close()
				return "", werr
			}
			_, _ = h.Write(buf[:n])
			written += int64(n)
			if total > 0 {
				pct := int(written * 100 / total)
				if pct >= lastPct+10 || pct == 100 {
					lastPct = pct
					logLine(fmt.Sprintf("下载进度: %d%% (%.1f / %.1f MB)", pct, float64(written)/1048576, float64(total)/1048576))
				}
			}
		}
		if err == io.EOF {
			break
		}
		if err != nil {
			_ = f.Close()
			return "", fmt.Errorf("下载中断: %w", err)
		}
	}
	if err := f.Close(); err != nil {
		return "", err
	}

	if meta.SHA512 != "" {
		got := base64.StdEncoding.EncodeToString(h.Sum(nil))
		if got != meta.SHA512 {
			return "", fmt.Errorf("SHA-512 完整性校验不匹配，已中止安装")
		}
		logLine("SHA-512 官方完整性校验通过 ✓")
	}

	logLine("正在静默安装桌面客户端（请稍候，约 10~30 秒）...")
	cmd := procutil.HideWindow(exec.CommandContext(ctx, dst, "/S"))
	if out, err := cmd.CombinedOutput(); err != nil {
		return "", fmt.Errorf("安装程序退出异常: %w (%s)", err, strings.TrimSpace(string(out)))
	}
	return verLabel, nil
}
