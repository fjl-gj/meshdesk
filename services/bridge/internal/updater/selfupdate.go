package updater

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
	"os/exec"
	"runtime"
	"strings"
	"time"
)

func validateGhProxy(raw string) (string, error) {
	p := strings.TrimSpace(raw)
	if p == "" {
		return "", nil
	}
	u, err := url.Parse(p)
	if err != nil || u.Scheme != "https" || u.Host == "" || u.User != nil {
		return "", fmt.Errorf("加速代理地址无效：仅允许 https:// 公网域名")
	}
	h := strings.ToLower(u.Hostname())
	if h == "" || h == "localhost" || strings.HasSuffix(h, ".local") || strings.HasSuffix(h, ".internal") {
		return "", fmt.Errorf("加速代理地址不允许指向本机或内网域名")
	}
	if ip := net.ParseIP(h); ip != nil {
		if ip.IsLoopback() || ip.IsPrivate() || ip.IsLinkLocalUnicast() || ip.IsLinkLocalMulticast() || ip.IsUnspecified() {
			return "", fmt.Errorf("加速代理地址不允许指向本机或内网 IP")
		}
	}
	if !strings.HasSuffix(p, "/") {
		p += "/"
	}
	return p, nil
}

func isValidSHA256Hex(s string) bool {
	if len(s) != 64 {
		return false
	}
	_, err := hex.DecodeString(s)
	return err == nil
}

const (
	repoSlug       = "fjl-gj/meshdesk"
	officialMirror = "https://dl.meshdeskai.com/"
)

type ReleaseInfo struct {
	Current      string            `json:"current"`
	Latest       string            `json:"latest"`
	BridgeLatest string            `json:"bridgeLatest"`
	RelayLatest  string            `json:"relayLatest"`
	MobileLatest string            `json:"mobileLatest"`
	HasUpdate    bool              `json:"hasUpdate"`
	Notes        string            `json:"notes"`
	AssetSHA256  map[string]string `json:"-"`
}

type releaseManifest struct {
	Tag        string `json:"tag"`
	Notes      string `json:"notes"`
	Components map[string]struct {
		Version string `json:"version"`
	} `json:"components"`
	Assets map[string]struct {
		SHA256 string `json:"sha256"`
	} `json:"assets"`
}

func fetchManifest(client *http.Client, rawURL, ghProxy string) *releaseManifest {
	if rawURL == "" {
		return nil
	}
	u := strings.TrimSpace(ghProxy) + rawURL
	req, _ := http.NewRequest(http.MethodGet, u, nil)
	req.Header.Set("User-Agent", "meshdesk-updater")
	resp, err := client.Do(req)
	if err != nil {
		return nil
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil
	}
	var m releaseManifest
	if json.NewDecoder(io.LimitReader(resp.Body, 1<<20)).Decode(&m) != nil {
		return nil
	}
	return &m
}

func infoFromManifest(currentVersion string, m *releaseManifest) (ReleaseInfo, bool) {
	if m == nil || strings.TrimSpace(m.Tag) == "" {
		return ReleaseInfo{}, false
	}
	fb := cleanVer(m.Tag)
	bridgeLat, relayLat, mobileLat := fb, fb, fb
	if v := cleanVer(m.Components["bridge"].Version); v != "" {
		bridgeLat = v
	}
	if v := cleanVer(m.Components["relay"].Version); v != "" {
		relayLat = v
	}
	if v := cleanVer(m.Components["mobile"].Version); v != "" {
		mobileLat = v
	}
	shaMap := map[string]string{}
	for name, meta := range m.Assets {
		if meta.SHA256 != "" {
			shaMap[name] = strings.ToLower(strings.TrimSpace(meta.SHA256))
		}
	}
	return ReleaseInfo{
		Current:      currentVersion,
		Latest:       m.Tag,
		BridgeLatest: "v" + bridgeLat,
		RelayLatest:  "v" + relayLat,
		MobileLatest: "v" + mobileLat,
		HasUpdate:    isNewerSemver(bridgeLat, cleanVer(currentVersion)),
		Notes:        strings.TrimSpace(m.Notes),
		AssetSHA256:  shaMap,
	}, true
}

func cleanVer(v string) string {
	s := strings.TrimPrefix(strings.TrimSpace(v), "v")
	if idx := strings.Index(s, "-"); idx > 0 {
		s = s[:idx]
	}
	return s
}

func CheckLatest(currentVersion, ghProxy string) (ReleaseInfo, error) {
	cleanProxy, err := validateGhProxy(ghProxy)
	if err != nil {
		return ReleaseInfo{}, err
	}
	client := &http.Client{Timeout: 12 * time.Second}
	latestManifestURL := fmt.Sprintf("https://github.com/%s/releases/latest/download/release-manifest.json", repoSlug)
	manifestProxies := []string{}
	if cleanProxy != "" {
		manifestProxies = append(manifestProxies, cleanProxy)
	}
	if cleanProxy != officialMirror {
		manifestProxies = append(manifestProxies, officialMirror)
	}
	for _, px := range manifestProxies {
		if info, ok := infoFromManifest(currentVersion, fetchManifest(client, latestManifestURL, px)); ok {
			return info, nil
		}
	}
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
		Assets  []struct {
			Name string `json:"name"`
			URL  string `json:"browser_download_url"`
		} `json:"assets"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&rel); err != nil || rel.TagName == "" {
		return ReleaseInfo{}, fmt.Errorf("解析版本信息失败 (HTTP %d)", resp.StatusCode)
	}
	fallbackVer := cleanVer(rel.TagName)
	bridgeLat, relayLat, mobileLat := fallbackVer, fallbackVer, fallbackVer
	shaMap := map[string]string{}
	for _, a := range rel.Assets {
		if a.Name == "release-manifest.json" && a.URL != "" {
			if m := fetchManifest(client, a.URL, cleanProxy); m != nil {
				if v := cleanVer(m.Components["bridge"].Version); v != "" {
					bridgeLat = v
				}
				if v := cleanVer(m.Components["relay"].Version); v != "" {
					relayLat = v
				}
				if v := cleanVer(m.Components["mobile"].Version); v != "" {
					mobileLat = v
				}
				for name, meta := range m.Assets {
					if meta.SHA256 != "" {
						shaMap[name] = strings.ToLower(strings.TrimSpace(meta.SHA256))
					}
				}
			}
			break
		}
	}
	return ReleaseInfo{
		Current:      currentVersion,
		Latest:       rel.TagName,
		BridgeLatest: "v" + bridgeLat,
		RelayLatest:  "v" + relayLat,
		MobileLatest: "v" + mobileLat,
		HasUpdate:    isNewerSemver(bridgeLat, cleanVer(currentVersion)),
		Notes:        strings.TrimSpace(rel.Body),
		AssetSHA256:  shaMap,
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
	if runtime.GOOS == "darwin" && strings.EqualFold(strings.TrimSpace(prefix), "MeshDesk") {
		return "", fmt.Errorf("macOS 桌面版为 .app.zip 应用包，请前往 https://meshdeskai.com/studio 下载最新 MeshDesk-macos-%s.zip 覆盖安装", runtime.GOARCH)
	}
	cleanProxy, err := validateGhProxy(ghProxy)
	if err != nil {
		return "", err
	}
	info, err := CheckLatest(currentVersion, cleanProxy)
	if err != nil {
		return "", err
	}
	ext := ""
	if runtime.GOOS == "windows" {
		ext = ".exe"
	}
	asset := fmt.Sprintf("%s-%s-%s%s", prefix, runtime.GOOS, runtime.GOARCH, ext)
	expected := strings.ToLower(strings.TrimSpace(info.AssetSHA256[asset]))
	if !isValidSHA256Hex(expected) {
		return "", fmt.Errorf("版本清单缺少 %s 的有效 SHA-256 校验值，已拒绝覆盖（安全保护）", asset)
	}
	rawAssetURL := fmt.Sprintf("https://github.com/%s/releases/download/%s/%s",
		repoSlug, info.Latest, asset)
	candidates := buildDownloadCandidates(cleanProxy, rawAssetURL)

	exePath, err := os.Executable()
	if err != nil {
		return "", err
	}
	tmpPath := exePath + ".new"
	if err := downloadAndVerifyAsset(candidates, tmpPath, expected); err != nil {
		_ = os.Remove(tmpPath)
		return "", err
	}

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
	return info.BridgeLatest, nil
}

func buildDownloadCandidates(cleanProxy, rawAssetURL string) []string {
	prefixes := []string{}
	add := func(p string) {
		for _, ex := range prefixes {
			if ex == p {
				return
			}
		}
		prefixes = append(prefixes, p)
	}
	if cleanProxy != "" {
		add(cleanProxy)
	}
	add(officialMirror)
	add("https://gh-proxy.org/")
	add("https://ghfast.top/")
	add("") // direct GitHub fallback
	out := make([]string, 0, len(prefixes))
	for _, p := range prefixes {
		out = append(out, p+rawAssetURL)
	}
	return out
}

func downloadAndVerifyAsset(candidates []string, tmpPath, expectedSHA256 string) error {
	client := &http.Client{
		Timeout: 10 * time.Minute,
		Transport: &http.Transport{
			DialContext:           (&net.Dialer{Timeout: 15 * time.Second}).DialContext,
			TLSHandshakeTimeout:   15 * time.Second,
			ResponseHeaderTimeout: 25 * time.Second,
		},
	}
	var lastErr error
	for _, dlURL := range candidates {
		dlResp, err := client.Get(dlURL)
		if err != nil {
			lastErr = err
			continue
		}
		if dlResp.StatusCode != http.StatusOK {
			dlResp.Body.Close()
			lastErr = fmt.Errorf("下载失败 (HTTP %d): %s", dlResp.StatusCode, dlURL)
			continue
		}
		out, err := os.OpenFile(tmpPath, os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0o755)
		if err != nil {
			dlResp.Body.Close()
			return err
		}
		h := sha256.New()
		n, copyErr := io.Copy(io.MultiWriter(out, h), dlResp.Body)
		dlResp.Body.Close()
		out.Close()
		if copyErr != nil {
			lastErr = copyErr
			continue
		}
		if n < 1024*1024 {
			lastErr = fmt.Errorf("下载文件异常过小 (%d bytes)", n)
			continue
		}
		if got := hex.EncodeToString(h.Sum(nil)); got != expectedSHA256 {
			lastErr = fmt.Errorf("SHA-256 校验失败，已取消覆盖")
			continue
		}
		return nil
	}
	if lastErr == nil {
		lastErr = fmt.Errorf("无可用下载源")
	}
	return lastErr
}

// SpawnReplacement launches the newly replaced binary with the same arguments.
func SpawnReplacement() error {
	exePath, err := os.Executable()
	if err != nil {
		return err
	}
	cmd := exec.Command(exePath, os.Args[1:]...)
	cmd.Env = append(os.Environ(), "MESHDESK_RESTARTING=1")
	cmd.Stdout = os.Stdout
	cmd.Stderr = os.Stderr
	return cmd.Start()
}
