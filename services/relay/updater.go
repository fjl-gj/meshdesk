package main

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

const repoSlug = "fjl-gj/meshdesk"

func selfUpdateRelay(ghProxy string) error {
	client := &http.Client{Timeout: 60 * time.Second}
	apiURL := fmt.Sprintf("https://api.github.com/repos/%s/releases/latest", repoSlug)
	req, _ := http.NewRequest(http.MethodGet, apiURL, nil)
	req.Header.Set("User-Agent", "meshdesk-relay-updater")
	resp, err := client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()

	var rel struct{ TagName string `json:"tag_name"` }
	if err := json.NewDecoder(resp.Body).Decode(&rel); err != nil || rel.TagName == "" {
		return fmt.Errorf("failed to query latest release (HTTP %d)", resp.StatusCode)
	}
	asset := fmt.Sprintf("meshdesk-relay-%s-%s", runtime.GOOS, runtime.GOARCH)
	dlURL := fmt.Sprintf("%shttps://github.com/%s/releases/download/%s/%s",
		strings.TrimSpace(ghProxy), repoSlug, rel.TagName, asset)

	fmt.Printf("Updating meshdesk-relay (%s -> %s) from %s\n", relayVersion, rel.TagName, dlURL)
	dlResp, err := client.Get(dlURL)
	if err != nil {
		return err
	}
	defer dlResp.Body.Close()
	if dlResp.StatusCode != http.StatusOK {
		return fmt.Errorf("download failed (HTTP %d)", dlResp.StatusCode)
	}

	exePath, err := os.Executable()
	if err != nil {
		return err
	}
	tmp := exePath + ".new"
	f, err := os.OpenFile(tmp, os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0o755)
	if err != nil {
		return err
	}
	if _, err := io.Copy(f, dlResp.Body); err != nil {
		f.Close()
		_ = os.Remove(tmp)
		return err
	}
	f.Close()
	if err := os.Rename(tmp, exePath); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	fmt.Printf("Updated to %s! Run: sudo systemctl restart meshdesk-relay\n", rel.TagName)
	return nil
}
