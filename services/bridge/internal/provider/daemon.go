package provider

import (
	"bufio"
	"context"
	"io"
	"strings"
	"sync"
	"time"
)

// tailBuffer is a concurrency-safe bounded writer that retains the trailing
// bytes of a child process's stderr so startup failures surface real causes.
type tailBuffer struct {
	mu  sync.Mutex
	max int
	buf []byte
}

func newTailBuffer(max int) *tailBuffer {
	if max <= 0 {
		max = 2048
	}
	return &tailBuffer{max: max}
}

func (b *tailBuffer) Write(p []byte) (int, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	if len(p) >= b.max {
		b.buf = append(b.buf[:0], p[len(p)-b.max:]...)
		return len(p), nil
	}
	if len(b.buf)+len(p) > b.max {
		drop := len(b.buf) + len(p) - b.max
		b.buf = append(b.buf[:0], b.buf[drop:]...)
	}
	b.buf = append(b.buf, p...)
	return len(p), nil
}

func (b *tailBuffer) String() string {
	b.mu.Lock()
	defer b.mu.Unlock()
	s := strings.TrimSpace(string(b.buf))
	if len(s) > 400 {
		s = s[len(s)-400:]
	}
	return strings.TrimSpace(s)
}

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

// StartDaemons starts the lightweight idle-reaper loop for the lazy-spawn
// ACP / App-Server process pool. Providers spawn lazily on first request or
// explicitly when the user clicks "Start" in the Desktop console.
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

	go func() {
		ticker := time.NewTicker(60 * time.Second)
		defer ticker.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
				reapIdleACPClients(15 * time.Minute)
				codexServerMu.Lock()
				c := codexServerClient
				codexServerMu.Unlock()
				if c != nil {
					c.reapIdleThreads(15 * time.Second)
				}
			}
		}
	}()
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

func acpRuntimeStatus(providerID string) (bool, int) {
	acpPoolMu.Lock()
	defer acpPoolMu.Unlock()
	for _, c := range acpPool {
		if c.providerID == providerID {
			if ok, pid := c.isRunning(); ok {
				return true, pid
			}
		}
	}
	return false, 0
}

func stopACPClientByProvider(providerID string) bool {
	acpPoolMu.Lock()
	var targets []*agyACPClient
	for _, c := range acpPool {
		if c.providerID == providerID {
			targets = append(targets, c)
		}
	}
	acpPoolMu.Unlock()
	stopped := false
	for _, c := range targets {
		if ok, _ := c.isRunning(); ok {
			stopped = true
		}
		c.shutdown()
	}
	return stopped
}

func reapIdleACPClients(maxIdle time.Duration) {
	acpPoolMu.Lock()
	clients := make([]*agyACPClient, 0, len(acpPool))
	for _, c := range acpPool {
		clients = append(clients, c)
	}
	acpPoolMu.Unlock()
	for _, c := range clients {
		c.reapIfIdle(maxIdle)
	}
}
