package main

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"runtime"
	"strings"
	"time"
)

func validateRelayGhProxy(raw string) (string, error) {
	p := strings.TrimSpace(raw)
	if p == "" {
		return "", nil
	}
	u, err := url.Parse(p)
	if err != nil || u.Scheme != "https" || u.Host == "" || u.User != nil {
		return "", fmt.Errorf("invalid ghProxy: must be https public host")
	}
	h := strings.ToLower(u.Hostname())
	if h == "" || h == "localhost" || strings.HasSuffix(h, ".local") || strings.HasSuffix(h, ".internal") {
		return "", fmt.Errorf("invalid ghProxy host")
	}
	if ip := net.ParseIP(h); ip != nil {
		if ip.IsLoopback() || ip.IsPrivate() || ip.IsLinkLocalUnicast() || ip.IsLinkLocalMulticast() || ip.IsUnspecified() {
			return "", fmt.Errorf("invalid ghProxy IP")
		}
	}
	if !strings.HasSuffix(p, "/") {
		p += "/"
	}
	return p, nil
}

const repoSlug = "fjl-gj/meshdesk"

type releaseManifest struct {
	Assets map[string]struct {
		SHA256 string `json:"sha256"`
		Size   int64  `json:"size"`
	} `json:"assets"`
}

func fetchExpectedSHA256(client *http.Client, ghProxy, tag, asset string) string {
	url := fmt.Sprintf("%shttps://github.com/%s/releases/download/%s/release-manifest.json",
		strings.TrimSpace(ghProxy), repoSlug, tag)
	resp, err := client.Get(url)
	if err != nil {
		return ""
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return ""
	}
	var m releaseManifest
	if json.NewDecoder(resp.Body).Decode(&m) != nil {
		return ""
	}
	return strings.ToLower(strings.TrimSpace(m.Assets[asset].SHA256))
}

func copyFile(src, dst string, mode os.FileMode) error {
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()
	out, err := os.OpenFile(dst, os.O_CREATE|os.O_TRUNC|os.O_WRONLY, mode)
	if err != nil {
		return err
	}
	if _, err := io.Copy(out, in); err != nil {
		out.Close()
		_ = os.Remove(dst)
		return err
	}
	return out.Close()
}

func selfUpdateRelay(ghProxy string) error {
	cleanProxy, err := validateRelayGhProxy(ghProxy)
	if err != nil {
		return err
	}
	client := &http.Client{Timeout: 90 * time.Second}
	apiURL := fmt.Sprintf("https://api.github.com/repos/%s/releases/latest", repoSlug)
	req, _ := http.NewRequest(http.MethodGet, apiURL, nil)
	req.Header.Set("User-Agent", "meshdesk-relay-updater")
	resp, err := client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()

	var rel struct{ TagName string `json:"tag_name"` }
	if err := json.NewDecoder(io.LimitReader(resp.Body, 1<<20)).Decode(&rel); err != nil || rel.TagName == "" {
		return fmt.Errorf("failed to query latest release (HTTP %d)", resp.StatusCode)
	}
	asset := fmt.Sprintf("meshdesk-relay-%s-%s", runtime.GOOS, runtime.GOARCH)
	expectedSHA := strings.ToLower(strings.TrimSpace(fetchExpectedSHA256(client, cleanProxy, rel.TagName, asset)))
	if len(expectedSHA) != 64 {
		return fmt.Errorf("release manifest missing valid sha256 for %s, refusing to overwrite", asset)
	}
	if _, derr := hex.DecodeString(expectedSHA); derr != nil {
		return fmt.Errorf("release manifest invalid sha256 for %s, refusing to overwrite", asset)
	}
	dlURL := fmt.Sprintf("%shttps://github.com/%s/releases/download/%s/%s",
		cleanProxy, repoSlug, rel.TagName, asset)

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
	h := sha256.New()
	n, copyErr := io.Copy(io.MultiWriter(f, h), dlResp.Body)
	f.Close()
	if copyErr != nil || n < 1024*1024 {
		_ = os.Remove(tmp)
		if copyErr != nil {
			return copyErr
		}
		return fmt.Errorf("downloaded binary too small (%d bytes)", n)
	}
	gotSHA := hex.EncodeToString(h.Sum(nil))
	if gotSHA != expectedSHA {
		_ = os.Remove(tmp)
		return fmt.Errorf("sha256 mismatch: expected %s, got %s", expectedSHA, gotSHA)
	}
	_ = copyFile(exePath, exePath+".bak", 0o755)
	if err := os.Rename(tmp, exePath); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	fmt.Printf("Updated to %s (verified)! Backup saved to %s.bak\n", rel.TagName, exePath)
	return nil
}
