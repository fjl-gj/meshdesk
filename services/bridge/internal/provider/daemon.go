package provider

import (
	"bufio"
	"context"
	"io"
	"strings"
	"sync"
	"time"
)

var (
	daemonMu      sync.Mutex
	daemonStarted bool
	daemonCtx     context.Context
	daemonCancel  context.CancelFunc
)

// readJSONLines reads newline-delimited JSON without bufio.Scanner's 64KB/8MB ceiling.
func readJSONLines(r io.Reader, onLine func(string)) {
	br := bufio.NewReaderSize(r, 64*1024)
	for {
		line, err := br.ReadBytes('\n')
		if len(line) > 0 {
			if s := strings.TrimSpace(string(line)); s != "" {
				onLine(s)
			}
		}
		if err != nil {
			return
		}
	}
}

// StartDaemons launches background supervisors that pre-warm and keep alive
// persistent provider daemons (agy acp + codex app-server) for low-latency reuse.
func StartDaemons(reg *Registry) {
	daemonMu.Lock()
	if daemonStarted {
		daemonMu.Unlock()
		return
	}
	daemonStarted = true
	daemonCtx, daemonCancel = context.WithCancel(context.Background())
	ctx := daemonCtx
	daemonMu.Unlock()

	if reg == nil {
		return
	}
	for _, info := range reg.ListInfo() {
		if !info.Available || info.BinaryPath == "" {
			continue
		}
		switch info.ID {
		case "antigravity":
			bin := info.BinaryPath
			go superviseDaemon(ctx, func(c context.Context) error {
				return getAgyACPClient(bin, "antigravity").ensureStarted(c)
			}, nil)
		case "codex":
			bin := info.BinaryPath
			go superviseDaemon(ctx, func(c context.Context) error {
				return getCodexAppServerClient(bin).ensureStarted(c)
			}, func() {
				getCodexAppServerClient(bin).reapIdleThreads(5 * time.Minute)
			})
		case "dsh":
			bin := info.BinaryPath
			go superviseDaemon(ctx, func(c context.Context) error {
				return getDshACPClient(bin).ensureStarted(c)
			}, nil)
		}
	}
}

func superviseDaemon(ctx context.Context, ensure func(context.Context) error, onTick func()) {
	backoff := 2 * time.Second
	ticker := time.NewTicker(30 * time.Second)
	defer ticker.Stop()

	tryStart := func() {
		startCtx, cancel := context.WithTimeout(ctx, 20*time.Second)
		err := ensure(startCtx)
		cancel()
		if err == nil {
			backoff = 2 * time.Second
		} else if backoff < 30*time.Second {
			backoff *= 2
		}
	}

	tryStart()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			tryStart()
			if onTick != nil {
				onTick()
			}
		}
	}
}

func stopDaemonSupervisors() {
	daemonMu.Lock()
	if daemonCancel != nil {
		daemonCancel()
		daemonCancel = nil
	}
	daemonStarted = false
	daemonMu.Unlock()
}
