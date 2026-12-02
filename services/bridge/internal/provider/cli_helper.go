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
}

var (
	binCacheMu sync.RWMutex
	binCache   = make(map[string]binCacheEntry)
)

const binCacheTTL = 5 * time.Minute

func detectBinary(names ...string) (string, string) {
	key := strings.Join(names, "|")
	binCacheMu.RLock()
	if e, ok := binCache[key]; ok && time.Since(e.checkedAt) < binCacheTTL {
		binCacheMu.RUnlock()
		return e.path, e.ver
	}
	binCacheMu.RUnlock()

	foundPath, foundVer := "", ""
	for _, name := range names {
		path, err := exec.LookPath(name)
		if err != nil {
			continue
		}
		ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
		out, _ := procutil.HideWindow(exec.CommandContext(ctx, path, "--version")).CombinedOutput()
		cancel()
		foundPath = path
		foundVer = strings.TrimSpace(strings.Split(string(out), "\n")[0])
		break
	}
	binCacheMu.Lock()
	binCache[key] = binCacheEntry{path: foundPath, ver: foundVer, checkedAt: time.Now()}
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
	cmd := procutil.HideWindow(exec.CommandContext(ctx, bin, args...))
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
