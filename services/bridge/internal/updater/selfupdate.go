package updater

import (
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"runtime"
	"strings"
	"time"
)

const repoSlug = "fjl-gj/antigravity-remote-app"

func SelfUpdate(prefix, currentVersion, ghProxy string) error {
	client := &http.Client{Timeout: 60 * time.Second}
	apiURL := fmt.Sprintf("https://api.github.com/repos/%s/releases/latest", repoSlug)
	req, _ := http.NewRequest(http.MethodGet, apiURL, nil)
	req.Header.Set("User-Agent", "agy-updater")
	resp, err := client.Do(req)
	if err != nil {
		return fmt.Errorf("检查最新版本失败: %w", err)
	}
	defer resp.Body.Close()

	var rel struct {
		TagName string `json:"tag_name"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&rel); err != nil || rel.TagName == "" {
		return fmt.Errorf("解析版本信息失败 (HTTP %d)", resp.StatusCode)
	}
	fmt.Printf("当前版本: %s | 最新版本: %s\n", currentVersion, rel.TagName)

	ext := ""
	if runtime.GOOS == "windows" {
		ext = ".exe"
	}
	asset := fmt.Sprintf("%s-%s-%s%s", prefix, runtime.GOOS, runtime.GOARCH, ext)
	dlURL := fmt.Sprintf("%shttps://github.com/%s/releases/download/%s/%s",
		strings.TrimSpace(ghProxy), repoSlug, rel.TagName, asset)

	fmt.Printf("正在下载: %s\n", dlURL)
	dlResp, err := client.Get(dlURL)
	if err != nil {
		return err
	}
	defer dlResp.Body.Close()
	if dlResp.StatusCode != http.StatusOK {
		return fmt.Errorf("下载失败 (HTTP %d)", dlResp.StatusCode)
	}

	exePath, err := os.Executable()
	if err != nil {
		return err
	}
	tmpPath := exePath + ".new"
	out, err := os.OpenFile(tmpPath, os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0o755)
	if err != nil {
		return err
	}
	if _, err := io.Copy(out, dlResp.Body); err != nil {
		out.Close()
		_ = os.Remove(tmpPath)
		return err
	}
	out.Close()

	backup := exePath + ".old"
	_ = os.Remove(backup)
	if err := os.Rename(exePath, backup); err != nil {
		_ = os.Remove(tmpPath)
		return err
	}
	if err := os.Rename(tmpPath, exePath); err != nil {
		_ = os.Rename(backup, exePath)
		return err
	}
	fmt.Printf("更新完成 (%s)！请重新启动程序。\n", rel.TagName)
	return nil
}
