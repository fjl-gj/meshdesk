package provider

import (
	"bufio"
	"bytes"
	"context"
	"fmt"
	"os"
	"os/exec"
	"strings"
	"sync"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/procutil"
)

type binCacheEntry struct {
	path      string
	ver       string
	checkedAt time.Time
	ttl       time.Duration
}

var (
	binCacheMu sync.RWMutex
	binCache   = make(map[string]binCacheEntry)
)

const (
	binCacheTTL        = 5 * time.Minute
	binCacheShortTTL   = 15 * time.Second
	binCacheMissingTTL = 10 * time.Second
)

// ClearBinaryCache invalidates all cached binary probe entries and refreshes
// process PATH so newly installed CLIs show up immediately.
func ClearBinaryCache() {
	RefreshProcessPath()
	binCacheMu.Lock()
	binCache = make(map[string]binCacheEntry)
	binCacheMu.Unlock()
}

func cleanVersionOutput(stdout, stderr string) string {
	pick := func(raw string) string {
		var fallback string
		for _, line := range strings.Split(raw, "\n") {
			t := strings.TrimSpace(line)
			if t == "" {
				continue
			}
			low := strings.ToLower(t)
			if strings.HasPrefix(low, "warning:") || strings.HasPrefix(low, "warn:") || strings.HasPrefix(low, "warn ") {
				continue
			}
			if NormalizeSemver(t) != "" {
				return t
			}
			if fallback == "" {
				fallback = t
			}
		}
		return fallback
	}
	if v := pick(stdout); v != "" {
		return v
	}
	return pick(stderr)
}

func detectBinary(names ...string) (string, string) {
	key := strings.Join(names, "|")
	binCacheMu.RLock()
	if e, ok := binCache[key]; ok {
		ttl := e.ttl
		if ttl <= 0 {
			ttl = binCacheTTL
		}
		if time.Since(e.checkedAt) < ttl {
			binCacheMu.RUnlock()
			return e.path, e.ver
		}
	}
	binCacheMu.RUnlock()

	foundPath, foundVer := "", ""
	verErr := false
	for _, name := range names {
		path, err := exec.LookPath(name)
		if err != nil {
			continue
		}
		ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		cmd := procutil.HideWindow(exec.CommandContext(ctx, path, "--version"))
		var outBuf, errBuf bytes.Buffer
		cmd.Stdout = &outBuf
		cmd.Stderr = &errBuf
		cerr := cmd.Run()
		cancel()
		foundPath = path
		foundVer = cleanVersionOutput(outBuf.String(), errBuf.String())
		if cerr != nil || foundVer == "" {
			verErr = true
		}
		break
	}
	ttl := binCacheTTL
	if foundPath == "" {
		ttl = binCacheMissingTTL
	} else if verErr {
		ttl = binCacheShortTTL
	}
	binCacheMu.Lock()
	binCache[key] = binCacheEntry{path: foundPath, ver: foundVer, checkedAt: time.Now(), ttl: ttl}
	binCacheMu.Unlock()
	return foundPath, foundVer
}

func runStreamLines(
	ctx context.Context,
	bin string,
	args []string,
	workdir string,
	onLine func(line string),
) error {
	return runStreamLinesWithEnv(ctx, bin, args, workdir, nil, onLine)
}

func runStreamLinesWithEnv(
	ctx context.Context,
	bin string,
	args []string,
	workdir string,
	extraEnv []string,
	onLine func(line string),
) error {
	cmd := procutil.HideWindow(exec.CommandContext(ctx, bin, args...))
	if len(extraEnv) > 0 {
		cmd.Env = append(os.Environ(), extraEnv...)
	}
	if workdir != "" {
		if info, err := os.Stat(workdir); err == nil && info.IsDir() {
			cmd.Dir = workdir
		}
	}
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return err
	}
	var stderrBuf bytes.Buffer
	cmd.Stderr = &stderrBuf

	if err := cmd.Start(); err != nil {
		return err
	}

	scanner := bufio.NewScanner(stdout)
	scanner.Buffer(make([]byte, 0, 64*1024), 4*1024*1024)
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if line != "" {
			onLine(line)
		}
	}

	waitErr := cmd.Wait()
	if waitErr != nil {
		msg := strings.TrimSpace(stderrBuf.String())
		if msg != "" {
			return fmt.Errorf("%w: %s", waitErr, msg)
		}
		return waitErr
	}
	return scanner.Err()
}
