package main

import (
	"context"
	"crypto/subtle"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/http/httputil"
	"strings"
	"sync"
	"time"

	"github.com/hashicorp/yamux"
)

type RelayHub struct {
	mu       sync.RWMutex
	secret   string
	sessions map[string]*yamux.Session
}

func NewRelayHub(secret string) *RelayHub {
	return &RelayHub{
		secret:   secret,
		sessions: make(map[string]*yamux.Session),
	}
}

func (h *RelayHub) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if r.URL.Path == "/_relay/health" {
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(map[string]any{"status": "ok", "zeroKnowledge": true})
		return
	}
	if r.URL.Path == "/_bridge/connect" {
		h.handleBridgeConnect(w, r)
		return
	}
	if strings.HasPrefix(r.URL.Path, "/r/") {
		h.handleProxy(w, r)
		return
	}
	http.NotFound(w, r)
}

func (h *RelayHub) handleBridgeConnect(w http.ResponseWriter, r *http.Request) {
	got := r.Header.Get("X-Relay-Secret")
	if subtle.ConstantTimeCompare([]byte(got), []byte(h.secret)) != 1 {
		http.Error(w, "forbidden", http.StatusForbidden)
		return
	}
	nodeID := strings.TrimSpace(r.URL.Query().Get("node"))
	if nodeID == "" || strings.Contains(nodeID, "/") {
		http.Error(w, "invalid node", http.StatusBadRequest)
		return
	}
	hj, ok := w.(http.Hijacker)
	if !ok {
		http.Error(w, "hijack unsupported", http.StatusInternalServerError)
		return
	}
	conn, bufrw, err := hj.Hijack()
	if err != nil {
		return
	}
	_, _ = bufrw.WriteString("HTTP/1.1 101 Switching Protocols\r\nUpgrade: agy-relay\r\nConnection: Upgrade\r\n\r\n")
	if err := bufrw.Flush(); err != nil {
		_ = conn.Close()
		return
	}

	cfg := yamux.DefaultConfig()
	cfg.KeepAliveInterval = 15 * time.Second
	cfg.ConnectionWriteTimeout = 20 * time.Second
	cfg.LogOutput = io.Discard

	sess, err := yamux.Client(conn, cfg)
	if err != nil {
		_ = conn.Close()
		return
	}

	h.mu.Lock()
	if old, exists := h.sessions[nodeID]; exists {
		_ = old.Close()
	}
	h.sessions[nodeID] = sess
	h.mu.Unlock()
	log.Printf("[relay] node online: %s (%s)", nodeID, r.RemoteAddr)

	go func() {
		<-sess.CloseChan()
		h.mu.Lock()
		if h.sessions[nodeID] == sess {
			delete(h.sessions, nodeID)
		}
		h.mu.Unlock()
		log.Printf("[relay] node offline: %s", nodeID)
	}()
}

func (h *RelayHub) handleProxy(w http.ResponseWriter, r *http.Request) {
	rest := strings.TrimPrefix(r.URL.Path, "/r/")
	parts := strings.SplitN(rest, "/", 2)
	nodeID := parts[0]
	targetPath := "/"
	if len(parts) == 2 {
		targetPath = "/" + parts[1]
	}

	h.mu.RLock()
	sess, ok := h.sessions[nodeID]
	h.mu.RUnlock()
	if !ok || sess.IsClosed() {
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusBadGateway)
		_ = json.NewEncoder(w).Encode(map[string]string{
			"error": fmt.Sprintf("bridge node '%s' is offline", nodeID),
		})
		return
	}

	proxy := &httputil.ReverseProxy{
		FlushInterval: -1,
		Rewrite: func(pr *httputil.ProxyRequest) {
			pr.Out.URL.Scheme = "http"
			pr.Out.URL.Host = "bridge.local"
			pr.Out.URL.Path = targetPath
			pr.Out.URL.RawPath = ""
			pr.Out.Host = "bridge.local"
		},
		Transport: &http.Transport{
			DialContext: func(_ context.Context, _, _ string) (net.Conn, error) {
				return sess.Open()
			},
			DisableCompression: true,
		},
	}
	proxy.ServeHTTP(w, r)
}
