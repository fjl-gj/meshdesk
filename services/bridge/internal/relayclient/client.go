package relayclient

import (
	"bufio"
	"context"
	"crypto/tls"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"time"

	"github.com/hashicorp/yamux"
)

type Status struct {
	Connected bool   `json:"connected"`
	LastError string `json:"lastError,omitempty"`
}

// Manager manages a single outbound relay tunnel that can be reconfigured live.
type Manager struct {
	mu        sync.RWMutex
	handler   http.Handler
	cancel    context.CancelFunc
	connected bool
	lastErr   string
}

func NewManager(handler http.Handler) *Manager {
	return &Manager{handler: handler}
}

func (m *Manager) Status() Status {
	m.mu.RLock()
	defer m.mu.RUnlock()
	return Status{Connected: m.connected, LastError: m.lastErr}
}

func (m *Manager) Apply(relayURL, secret, nodeID string) {
	m.mu.Lock()
	if m.cancel != nil {
		m.cancel()
		m.cancel = nil
	}
	m.connected = false
	m.lastErr = ""
	u := strings.TrimSpace(relayURL)
	if u == "" {
		m.mu.Unlock()
		return
	}
	ctx, cancel := context.WithCancel(context.Background())
	m.cancel = cancel
	m.mu.Unlock()

	go m.runLoop(ctx, u, strings.TrimSpace(secret), strings.TrimSpace(nodeID))
}

func (m *Manager) runLoop(ctx context.Context, relayURL, secret, nodeID string) {
	backoff := 2 * time.Second
	for {
		if ctx.Err() != nil {
			return
		}
		connectedOnce, err := m.connectAndServe(ctx, relayURL, secret, nodeID)
		if ctx.Err() != nil {
			return
		}
		if connectedOnce {
			backoff = 2 * time.Second
		}
		m.mu.Lock()
		m.connected = false
		if err != nil {
			m.lastErr = err.Error()
			log.Printf("[relay] disconnected (%v), reconnecting in %s...", err, backoff)
		} else {
			m.lastErr = "tunnel closed"
			log.Printf("[relay] tunnel closed, reconnecting in %s...", backoff)
		}
		m.mu.Unlock()
		select {
		case <-ctx.Done():
			return
		case <-time.After(backoff):
		}
		if backoff < 15*time.Second {
			backoff *= 2
		}
	}
}

func (m *Manager) connectAndServe(ctx context.Context, relayURL, secret, nodeID string) (bool, error) {
	u, err := url.Parse(strings.TrimSpace(relayURL))
	if err != nil || u.Host == "" {
		return false, fmt.Errorf("invalid relay url: %s", relayURL)
	}
	addr := u.Host
	if !strings.Contains(addr, ":") {
		if u.Scheme == "https" {
			addr += ":443"
		} else {
			addr += ":80"
		}
	}

	dialer := &net.Dialer{Timeout: 10 * time.Second}
	var conn net.Conn
	if u.Scheme == "https" {
		tlsDialer := &tls.Dialer{NetDialer: dialer, Config: &tls.Config{ServerName: u.Hostname()}}
		conn, err = tlsDialer.DialContext(ctx, "tcp", addr)
	} else {
		conn, err = dialer.DialContext(ctx, "tcp", addr)
	}
	if err != nil {
		return false, err
	}
	defer conn.Close()

	reqStr := fmt.Sprintf(
		"POST /_bridge/connect?node=%s HTTP/1.1\r\nHost: %s\r\nUpgrade: meshdesk-relay\r\nConnection: Upgrade\r\nX-Relay-Secret: %s\r\n\r\n",
		url.QueryEscape(nodeID), u.Host, secret,
	)
	_ = conn.SetDeadline(time.Now().Add(15 * time.Second))
	if _, err := io.WriteString(conn, reqStr); err != nil {
		return false, err
	}

	br := bufio.NewReader(conn)
	resp, err := http.ReadResponse(br, &http.Request{Method: http.MethodPost})
	if err != nil {
		return false, err
	}
	if resp.StatusCode != http.StatusSwitchingProtocols {
		return false, fmt.Errorf("relay rejected handshake: HTTP %d", resp.StatusCode)
	}
	_ = conn.SetDeadline(time.Time{})

	cfg := yamux.DefaultConfig()
	cfg.KeepAliveInterval = 15 * time.Second
	cfg.ConnectionWriteTimeout = 20 * time.Second
	cfg.LogOutput = io.Discard

	var tunnelConn net.Conn = conn
	if br.Buffered() > 0 {
		tunnelConn = &bufferedConn{Conn: conn, r: br}
	}
	sess, err := yamux.Server(tunnelConn, cfg)
	if err != nil {
		return false, err
	}
	defer sess.Close()

	done := make(chan struct{})
	go func() {
		select {
		case <-ctx.Done():
			_ = sess.Close()
			_ = conn.Close()
		case <-done:
		}
	}()
	defer close(done)

	m.mu.Lock()
	m.connected = true
	m.lastErr = ""
	m.mu.Unlock()
	log.Printf("[relay] connected to %s as node '%s'", u.Host, nodeID)
	srv := &http.Server{Handler: m.handler}
	return true, srv.Serve(sess)
}

type bufferedConn struct {
	net.Conn
	r io.Reader
}

func (b *bufferedConn) Read(p []byte) (int, error) {
	return b.r.Read(p)
}
