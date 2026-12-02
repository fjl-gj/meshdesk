package updater

import (
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"runtime"
	"strings"
	"time"
)

const repoSlug = "fjl-gj/meshdesk"

type ReleaseInfo struct {
	Current   string `json:"current"`
	Latest    string `json:"latest"`
	HasUpdate bool   `json:"hasUpdate"`
	Notes     string `json:"notes"`
}

func CheckLatest(currentVersion string) (ReleaseInfo, error) {
	client := &http.Client{Timeout: 15 * time.Second}
	apiURL := fmt.Sprintf("https://api.github.com/repos/%s/releases/latest", repoSlug)
	req, _ := http.NewRequest(http.MethodGet, apiURL, nil)
	req.Header.Set("User-Agent", "meshdesk-updater")
	resp, err := client.Do(req)
	if err != nil {
		return ReleaseInfo{}, fmt.Errorf("检查最新版本失败: %w", err)
	}
	defer resp.Body.Close()
	var rel struct {
		TagName string `json:"tag_name"`
		Body    string `json:"body"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&rel); err != nil || rel.TagName == "" {
		return ReleaseInfo{}, fmt.Errorf("解析版本信息失败 (HTTP %d)", resp.StatusCode)
	}
	curClean := strings.TrimPrefix(strings.Split(currentVersion, "-")[0], "v")
	latClean := strings.TrimPrefix(strings.Split(rel.TagName, "-")[0], "v")
	return ReleaseInfo{
		Current:   currentVersion,
		Latest:    rel.TagName,
		HasUpdate: isNewerSemver(latClean, curClean),
		Notes:     strings.TrimSpace(rel.Body),
	}, nil
}

func isNewerSemver(latest, current string) bool {
	if latest == "" {
		return false
	}
	lp := strings.Split(latest, ".")
	cp := strings.Split(current, ".")
	for i := 0; i < 3; i++ {
		lv, cv := 0, 0
		if i < len(lp) {
			_, _ = fmt.Sscanf(lp[i], "%d", &lv)
		}
		if i < len(cp) {
			_, _ = fmt.Sscanf(cp[i], "%d", &cv)
		}
		if lv != cv {
			return lv > cv
		}
	}
	return false
}

func SelfUpdate(prefix, currentVersion, ghProxy string) (string, error) {
	info, err := CheckLatest(currentVersion)
	if err != nil {
		return "", err
	}
	ext := ""
	if runtime.GOOS == "windows" {
		ext = ".exe"
	}
	asset := fmt.Sprintf("%s-%s-%s%s", prefix, runtime.GOOS, runtime.GOARCH, ext)
	dlURL := fmt.Sprintf("%shttps://github.com/%s/releases/download/%s/%s",
		strings.TrimSpace(ghProxy), repoSlug, info.Latest, asset)

	client := &http.Client{Timeout: 90 * time.Second}
	dlResp, err := client.Get(dlURL)
	if err != nil {
		return "", err
	}
	defer dlResp.Body.Close()
	if dlResp.StatusCode != http.StatusOK {
		return "", fmt.Errorf("下载失败 (HTTP %d): %s", dlResp.StatusCode, dlURL)
	}

	exePath, err := os.Executable()
	if err != nil {
		return "", err
	}
	tmpPath := exePath + ".new"
	out, err := os.OpenFile(tmpPath, os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0o755)
	if err != nil {
		return "", err
	}
	if _, err := io.Copy(out, dlResp.Body); err != nil {
		out.Close()
		_ = os.Remove(tmpPath)
		return "", err
	}
	out.Close()

	backup := exePath + ".old"
	_ = os.Remove(backup)
	if err := os.Rename(exePath, backup); err != nil {
		_ = os.Remove(tmpPath)
		return "", err
	}
	if err := os.Rename(tmpPath, exePath); err != nil {
		_ = os.Rename(backup, exePath)
		return "", err
	}
	return info.Latest, nil
}

// SpawnReplacement launches the newly replaced binary with the same arguments.
func SpawnReplacement() error {
	exePath, err := os.Executable()
	if err != nil {
		return err
	}
	cmd := exec.Command(exePath, os.Args[1:]...)
	cmd.Stdout = os.Stdout
	cmd.Stderr = os.Stderr
	return cmd.Start()
}
