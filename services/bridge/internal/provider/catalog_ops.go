package provider

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"regexp"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"time"
)

var semverRe = regexp.MustCompile(`(\d+)\.(\d+)\.(\d+)(?:[-+][0-9A-Za-z.-]+)?`)

// NormalizeSemver extracts a clean X.Y.Z version string from CLI --version output.
func NormalizeSemver(raw string) string {
	m := semverRe.FindString(strings.TrimSpace(raw))
	return strings.TrimSpace(m)
}

// IsNewerVersion returns true when candidate semver is strictly newer than current.
func IsNewerVersion(candidate, current string) bool {
	cClean := NormalizeSemver(candidate)
	curClean := NormalizeSemver(current)
	if cClean == "" {
		return false
	}
	if curClean == "" {
		return true
	}
	parse := func(v string) ([3]int, string) {
		core, pre, _ := strings.Cut(v, "-")
		parts := strings.Split(core, ".")
		var nums [3]int
		for i := 0; i < 3 && i < len(parts); i++ {
			nums[i], _ = strconv.Atoi(parts[i])
		}
		return nums, pre
	}
	cn, cPre := parse(cClean)
	on, oPre := parse(curClean)
	for i := 0; i < 3; i++ {
		if cn[i] != on[i] {
			return cn[i] > on[i]
		}
	}
	if cPre == "" && oPre != "" {
		return true
	}
	if cPre != "" && oPre == "" {
		return false
	}
	return cPre > oPre
}

// DetectHostEnv checks availability of host prerequisites (node, npm, git, winget/brew).
func DetectHostEnv() HostEnvStatus {
	tools := map[string]EnvToolStatus{}
	probe := func(key string, names ...string) {
		p, v := detectBinary(names...)
		tools[key] = EnvToolStatus{
			Available: p != "",
			Path:      p,
			Version:   v,
		}
	}
	probe("node", "node", "node.exe")
	probe("npm", "npm", "npm.cmd", "npm.exe")
	probe("git", "git", "git.exe")
	if runtime.GOOS == "windows" {
		probe("winget", "winget", "winget.exe")
	} else {
		probe("brew", "brew")
	}
	return HostEnvStatus{OS: runtime.GOOS, RuntimeDir: GetRuntimeDir(), Tools: tools}
}

func fetchNpmLatestVersion(ctx context.Context, pkg string) (string, error) {
	registries := []string{
		"https://registry.npmmirror.com/" + pkg + "/latest",
		"https://registry.npmjs.org/" + pkg + "/latest",
	}
	client := &http.Client{Timeout: 6 * time.Second}
	var lastErr error
	for _, u := range registries {
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
		if err != nil {
			lastErr = err
			continue
		}
		req.Header.Set("Accept", "application/json")
		req.Header.Set("User-Agent", "MeshDesk-AgentManager/1.0")
		resp, err := client.Do(req)
		if err != nil {
			lastErr = err
			continue
		}
		var doc struct {
			Version string `json:"version"`
		}
		decErr := json.NewDecoder(resp.Body).Decode(&doc)
		resp.Body.Close()
		if resp.StatusCode == http.StatusOK && decErr == nil && strings.TrimSpace(doc.Version) != "" {
			return strings.TrimSpace(doc.Version), nil
		}
		lastErr = fmt.Errorf("registry HTTP %d", resp.StatusCode)
	}
	if lastErr == nil {
		lastErr = fmt.Errorf("unable to fetch latest version")
	}
	return "", lastErr
}

// CheckLatestVersions concurrently checks upstream latest versions for npm-managed providers.
// If targetID is non-empty, only that provider is checked.
func (r *Registry) CheckLatestVersions(ctx context.Context, targetID string) map[string]VersionCheckResult {
	targetID = strings.ToLower(strings.TrimSpace(targetID))
	infos := r.ListInfo()
	out := make(map[string]VersionCheckResult)
	var mu sync.Mutex
	var wg sync.WaitGroup

	for _, info := range infos {
		if targetID != "" && info.ID != targetID {
			continue
		}
		if info.InstallMethod != "npm" || info.PackageName == "" {
			continue
		}
		wg.Add(1)
		go func(p ProviderInfo) {
			defer wg.Done()
			res := VersionCheckResult{
				ID:               p.ID,
				PackageName:      p.PackageName,
				InstalledVersion: p.CleanVersion,
			}
			lat, err := fetchNpmLatestVersion(ctx, p.PackageName)
			if err != nil {
				res.Error = err.Error()
			} else {
				res.LatestVersion = lat
				if p.Available {
					res.HasUpdate = IsNewerVersion(lat, p.CleanVersion)
				}
			}
			mu.Lock()
			out[p.ID] = res
			mu.Unlock()
		}(info)
	}
	wg.Wait()
	return out
}
