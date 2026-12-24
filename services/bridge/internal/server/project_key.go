package server

import (
	"bufio"
	"crypto/sha256"
	"encoding/hex"
	"io"
	"net/url"
	"os"
	"path/filepath"
	"strings"
)

// Match clones using the origin only. Never send a remote URL (it may
// include credentials) or invoke Git in a discovered working directory.
func projectKey(dir string, cache map[string]string) string {
	if !filepath.IsAbs(dir) || strings.HasPrefix(filepath.ToSlash(dir), "//") {
		return ""
	}
	dir = filepath.Clean(dir)
	if key, ok := cache[dir]; ok {
		return key
	}
	key := ""
	defer func() { cache[dir] = key }()
	gitDir := filepath.Join(dir, ".git")
	fi, err := os.Lstat(gitDir)
	if os.IsNotExist(err) {
		if parent := filepath.Dir(dir); parent != dir {
			key = projectKey(parent, cache)
		}
		return key
	}
	if err != nil || !fi.IsDir() {
		return ""
	}
	path := filepath.Join(gitDir, "config")
	if fi, err = os.Lstat(path); err != nil || !fi.Mode().IsRegular() {
		return ""
	}
	f, err := os.Open(path)
	if err != nil {
		return ""
	}
	defer f.Close()
	sc := bufio.NewScanner(io.LimitReader(f, 128<<10))
	origin := false
	for sc.Scan() {
		line := strings.TrimSpace(sc.Text())
		if strings.HasPrefix(line, "[") {
			origin = strings.EqualFold(line, `[remote "origin"]`)
			continue
		}
		field, value, ok := strings.Cut(line, "=")
		if !origin || !ok || !strings.EqualFold(strings.TrimSpace(field), "url") {
			continue
		}
		key = originKey(strings.Trim(strings.TrimSpace(value), `"`))
		break
	}
	return key
}

func originKey(raw string) string {
	// Normalize scp-like and HTTPS/SSH clone URLs.
	if !strings.Contains(raw, "://") {
		host, path, ok := strings.Cut(raw, ":")
		if !ok || len(host) < 2 || strings.ContainsAny(host, `/\`) {
			return ""
		}
		raw = "ssh://" + host + "/" + path
	}
	u, err := url.Parse(raw)
	if err != nil || u.Hostname() == "" {
		return ""
	}
	switch u.Scheme {
	case "https", "http", "ssh", "git":
	default:
		return ""
	}
	path := strings.TrimSuffix(strings.Trim(u.Path, "/"), ".git")
	if path == "" {
		return ""
	}
	host := strings.ToLower(u.Hostname())
	if port := u.Port(); port != "" && !(u.Scheme == "ssh" && port == "22" || u.Scheme == "https" && port == "443" || u.Scheme == "http" && port == "80") {
		host += ":" + port
	}
	digest := sha256.Sum256([]byte(host + "/" + path))
	return hex.EncodeToString(digest[:])
}
