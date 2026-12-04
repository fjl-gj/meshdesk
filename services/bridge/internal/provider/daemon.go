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
					c.reapIdleThreads(5 * time.Minute)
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
