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
	"os"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/hashicorp/yamux"
)

type RelayHub struct {
	mu            sync.RWMutex
	secret        string
	disableUpdate bool
	startedAt     time.Time
	sessions      map[string]*yamux.Session
	connSince     map[string]time.Time
}

func NewRelayHub(secret string, disableUpdate bool) *RelayHub {
	return &RelayHub{
		secret:        secret,
		disableUpdate: disableUpdate,
		startedAt:     time.Now(),
		sessions:      make(map[string]*yamux.Session),
		connSince:     make(map[string]time.Time),
	}
}

func (h *RelayHub) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if r.URL.Path == "/_relay/health" {
		h.mu.RLock()
		online := 0
		for _, s := range h.sessions {
			if !s.IsClosed() {
				online++
			}
		}
		h.mu.RUnlock()
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(map[string]any{
			"status":              "ok",
			"version":             relayVersion,
			"zeroKnowledge":       true,
			"remoteUpdateEnabled": !h.disableUpdate,
			"uptimeSec":           int64(time.Since(h.startedAt).Seconds()),
			"onlineNodes":         online,
		})
		return
	}
	if r.URL.Path == "/_relay/nodes" && r.Method == http.MethodGet {
		h.handleListNodes(w, r)
		return
	}
	if r.URL.Path == "/_relay/update" && r.Method == http.MethodPost {
		h.handleRemoteUpdate(w, r)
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
	_, _ = bufrw.WriteString("HTTP/1.1 101 Switching Protocols\r\nUpgrade: meshdesk-relay\r\nConnection: Upgrade\r\n\r\n")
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
	h.connSince[nodeID] = time.Now()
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

func (h *RelayHub) handleRemoteUpdate(w http.ResponseWriter, r *http.Request) {
	if h.disableUpdate {
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusForbidden)
		_ = json.NewEncoder(w).Encode(map[string]string{
			"error": "远程更新已由服务端禁用 (RELAY_DISABLE_UPDATE=1)",
		})
		return
	}
	got := r.Header.Get("X-Relay-Secret")
	if subtle.ConstantTimeCompare([]byte(got), []byte(h.secret)) != 1 {
		http.Error(w, "forbidden", http.StatusForbidden)
		return
	}
	var body struct {
		GhProxy string `json:"ghProxy"`
	}
	_ = json.NewDecoder(r.Body).Decode(&body)
	if err := selfUpdateRelay(body.GhProxy); err != nil {
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusBadGateway)
		_ = json.NewEncoder(w).Encode(map[string]string{"error": err.Error()})
		return
	}
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(map[string]any{
		"ok":      true,
		"message": "中继已覆盖更新，正在由 systemd 自动重启...",
	})
	if f, ok := w.(http.Flusher); ok {
		f.Flush()
	}
	go func() {
		time.Sleep(400 * time.Millisecond)
		os.Exit(0)
	}()
}

func (h *RelayHub) handleListNodes(w http.ResponseWriter, r *http.Request) {
	got := r.Header.Get("X-Relay-Secret")
	if subtle.ConstantTimeCompare([]byte(got), []byte(h.secret)) != 1 {
		http.Error(w, "forbidden", http.StatusForbidden)
		return
	}
	type nodeInfo struct {
		ID          string `json:"id"`
		ConnectedAt string `json:"connectedAt"`
	}
	h.mu.RLock()
	nodes := make([]nodeInfo, 0, len(h.sessions))
	for id, sess := range h.sessions {
		if sess.IsClosed() {
			continue
		}
		since := h.connSince[id]
		nodes = append(nodes, nodeInfo{ID: id, ConnectedAt: since.UTC().Format(time.RFC3339)})
	}
	h.mu.RUnlock()
	sort.Slice(nodes, func(i, j int) bool { return nodes[i].ID < nodes[j].ID })
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(map[string]any{
		"version":   relayVersion,
		"uptimeSec": int64(time.Since(h.startedAt).Seconds()),
		"nodes":     nodes,
	})
}
