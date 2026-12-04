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

type nodeConn struct {
	sess      *yamux.Session
	since     time.Time
	transport *http.Transport
	proxy     *httputil.ReverseProxy
}

func newNodeConn(sess *yamux.Session) *nodeConn {
	tr := &http.Transport{
		DialContext: func(_ context.Context, _, _ string) (net.Conn, error) {
			return sess.Open()
		},
		MaxIdleConns:        16,
		MaxIdleConnsPerHost: 16,
		IdleConnTimeout:     90 * time.Second,
		DisableCompression:  true,
	}
	proxy := &httputil.ReverseProxy{
		FlushInterval: -1,
		Transport:     tr,
		Rewrite: func(pr *httputil.ProxyRequest) {
			pr.Out.URL.Scheme = "http"
			pr.Out.URL.Host = "bridge.local"
			pr.Out.Host = "bridge.local"
			rest := strings.TrimPrefix(pr.In.URL.Path, "/r/")
			parts := strings.SplitN(rest, "/", 2)
			if len(parts) == 2 {
				pr.Out.URL.Path = "/" + parts[1]
			} else {
				pr.Out.URL.Path = "/"
			}
			pr.Out.URL.RawPath = ""
		},
		ErrorHandler: func(w http.ResponseWriter, _ *http.Request, err error) {
			w.Header().Set("Content-Type", "application/json")
			w.WriteHeader(http.StatusBadGateway)
			_ = json.NewEncoder(w).Encode(map[string]string{
				"error": "bridge tunnel unavailable: " + err.Error(),
			})
		},
	}
	return &nodeConn{
		sess:      sess,
		since:     time.Now(),
		transport: tr,
		proxy:     proxy,
	}
}

type RelayHub struct {
	mu            sync.RWMutex
	secret        string
	disableUpdate bool
	startedAt     time.Time
	nodes         map[string]*nodeConn
}

func NewRelayHub(secret string, disableUpdate bool) *RelayHub {
	return &RelayHub{
		secret:        secret,
		disableUpdate: disableUpdate,
		startedAt:     time.Now(),
		nodes:         make(map[string]*nodeConn),
	}
}

func (h *RelayHub) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if r.URL.Path == "/_relay/health" {
		h.mu.RLock()
		online := 0
		for _, nc := range h.nodes {
			if !nc.sess.IsClosed() {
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

	nc := newNodeConn(sess)

	h.mu.Lock()
	if old, exists := h.nodes[nodeID]; exists {
		old.transport.CloseIdleConnections()
		_ = old.sess.Close()
	}
	h.nodes[nodeID] = nc
	h.mu.Unlock()
	log.Printf("[relay] node online: %s (%s)", nodeID, r.RemoteAddr)

	go func() {
		<-sess.CloseChan()
		nc.transport.CloseIdleConnections()
		h.mu.Lock()
		if h.nodes[nodeID] == nc {
			delete(h.nodes, nodeID)
		}
		h.mu.Unlock()
		log.Printf("[relay] node offline: %s", nodeID)
	}()
}

func (h *RelayHub) handleProxy(w http.ResponseWriter, r *http.Request) {
	rest := strings.TrimPrefix(r.URL.Path, "/r/")
	parts := strings.SplitN(rest, "/", 2)
	nodeID := parts[0]

	h.mu.RLock()
	nc, ok := h.nodes[nodeID]
	h.mu.RUnlock()
	if !ok || nc.sess.IsClosed() {
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusBadGateway)
		_ = json.NewEncoder(w).Encode(map[string]string{
			"error": fmt.Sprintf("bridge node '%s' is offline", nodeID),
		})
		return
	}

	nc.proxy.ServeHTTP(w, r)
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
	nodes := make([]nodeInfo, 0, len(h.nodes))
	for id, nc := range h.nodes {
		if nc.sess.IsClosed() {
			continue
		}
		nodes = append(nodes, nodeInfo{ID: id, ConnectedAt: nc.since.UTC().Format(time.RFC3339)})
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
