package main

import (
	"context"
	"crypto/sha256"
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

const maxConcurrentStreamsPerNode = 32

type nodeConn struct {
	sess      *yamux.Session
	since     time.Time
	ownerUID  string
	expiresAt int64
	transport *http.Transport
	proxy     *httputil.ReverseProxy
	sem       chan struct{}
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
			realIP := relayClientIP(pr.In)
			pr.Out.Header.Set("X-Real-IP", realIP)
			pr.Out.Header.Set("X-Forwarded-For", realIP)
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
			setProxyErrorCORS(w)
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
		sem:       make(chan struct{}, maxConcurrentStreamsPerNode),
	}
}

type RelayHub struct {
	mu            sync.RWMutex
	secret        string
	tokenKey      string
	disableUpdate bool
	startedAt     time.Time
	nodes         map[string]*nodeConn
	revoked       *RevocationList
	authLimiter   *ipRateLimiter
	proxyLimiter  *ipRateLimiter
}

func (h *RelayHub) SetRevocationFile(path string) {
	if strings.TrimSpace(path) != "" {
		h.revoked = NewRevocationList(path)
	}
}

func (h *RelayHub) isRevoked(uid string) bool {
	return h.revoked != nil && h.revoked.IsRevoked(uid)
}

func NewRelayHub(secret string, disableUpdate bool) *RelayHub {
	return NewRelayHubWithTokenKey(secret, "", disableUpdate)
}

func NewRelayHubWithTokenKey(secret, tokenKey string, disableUpdate bool) *RelayHub {
	return &RelayHub{
		secret:        secret,
		tokenKey:      strings.TrimSpace(tokenKey),
		disableUpdate: disableUpdate,
		startedAt:     time.Now(),
		nodes:         make(map[string]*nodeConn),
		authLimiter:   newIPRateLimiter(30, time.Minute),
		proxyLimiter:  newIPRateLimiter(300, time.Minute),
	}
}

func setProxyErrorCORS(w http.ResponseWriter) {
	w.Header().Set("Access-Control-Allow-Origin", "*")
	w.Header().Set("Access-Control-Allow-Headers", "Content-Type, X-MeshDesk-Device, X-MeshDesk-Ts, X-MeshDesk-Nonce, X-MeshDesk-Sig, X-MeshDesk-Sig-Ver")
	w.Header().Set("Access-Control-Allow-Methods", "GET, POST, DELETE, OPTIONS")
}

func writeRateLimitExceeded(w http.ResponseWriter) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(http.StatusTooManyRequests)
	_ = json.NewEncoder(w).Encode(map[string]string{
		"code":  "rate_limited",
		"error": "too many requests, please retry later",
	})
}

func (h *RelayHub) authorizeSecretOrToken(raw string) (isAdmin bool, claims TokenClaims, errCode string, err error) {
	if subtle.ConstantTimeCompare([]byte(raw), []byte(h.secret)) == 1 {
		return true, TokenClaims{}, "", nil
	}
	if h.tokenKey != "" && strings.HasPrefix(strings.TrimSpace(raw), relayTokenPrefix) {
		c, code, vErr := VerifyRelayToken(h.tokenKey, raw, time.Now())
		if vErr == nil && h.isRevoked(c.UID) {
			return false, c, "token_revoked", fmt.Errorf("该官方中继凭证已被吊销，请联系管理员或切换自建模式")
		}
		return false, c, code, vErr
	}
	return false, TokenClaims{}, "forbidden", fmt.Errorf("forbidden")
}

func (h *RelayHub) activeNodesForUIDLocked(uid, excludeNode string) int {
	if uid == "" {
		return 0
	}
	n := 0
	for id, nc := range h.nodes {
		if id == excludeNode || nc.sess.IsClosed() {
			continue
		}
		if nc.ownerUID == uid {
			n++
		}
	}
	return n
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
			"managedAuthEnabled":  h.tokenKey != "",
			"remoteUpdateEnabled": !h.disableUpdate,
			"uptimeSec":           int64(time.Since(h.startedAt).Seconds()),
			"onlineNodes":         online,
		})
		return
	}
	if r.URL.Path == "/_relay/token/verify" && (r.Method == http.MethodGet || r.Method == http.MethodPost) {
		if !h.authLimiter.Allow(relayClientIP(r)) {
			writeRateLimitExceeded(w)
			return
		}
		h.handleVerifyToken(w, r)
		return
	}
	if r.URL.Path == "/_relay/nodes" && r.Method == http.MethodGet {
		if !h.authLimiter.Allow(relayClientIP(r)) {
			writeRateLimitExceeded(w)
			return
		}
		h.handleListNodes(w, r)
		return
	}
	if r.URL.Path == "/_relay/update" && r.Method == http.MethodPost {
		if !h.authLimiter.Allow(relayClientIP(r)) {
			writeRateLimitExceeded(w)
			return
		}
		h.handleRemoteUpdate(w, r)
		return
	}
	if r.URL.Path == "/_bridge/connect" {
		if !h.authLimiter.Allow(relayClientIP(r)) {
			writeRateLimitExceeded(w)
			return
		}
		h.handleBridgeConnect(w, r)
		return
	}
	if strings.HasPrefix(r.URL.Path, "/r/") {
		if !h.proxyLimiter.Allow(relayClientIP(r)) {
			setProxyErrorCORS(w)
			writeRateLimitExceeded(w)
			return
		}
		h.handleProxy(w, r)
		return
	}
	http.NotFound(w, r)
}

func (h *RelayHub) handleBridgeConnect(w http.ResponseWriter, r *http.Request) {
	got := r.Header.Get("X-Relay-Secret")
	isAdmin, claims, errCode, authErr := h.authorizeSecretOrToken(got)
	if authErr != nil {
		status := http.StatusForbidden
		if errCode == "invalid_token" {
			status = http.StatusUnauthorized
		}
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(status)
		_ = json.NewEncoder(w).Encode(map[string]string{
			"code":  errCode,
			"error": authErr.Error(),
		})
		return
	}
	nodeID := strings.TrimSpace(r.URL.Query().Get("node"))
	if nodeID == "" || strings.Contains(nodeID, "/") {
		http.Error(w, "invalid node", http.StatusBadRequest)
		return
	}
	if !isAdmin {
		h.mu.RLock()
		active := h.activeNodesForUIDLocked(claims.UID, nodeID)
		if existing, exists := h.nodes[nodeID]; exists && !existing.sess.IsClosed() && existing.ownerUID != "" && existing.ownerUID != claims.UID {
			h.mu.RUnlock()
			w.Header().Set("Content-Type", "application/json")
			w.WriteHeader(http.StatusConflict)
			_ = json.NewEncoder(w).Encode(map[string]string{
				"code":  "node_conflict",
				"error": "节点 ID 已被其他账号占用，请更换主机名称或节点 ID",
			})
			return
		}
		h.mu.RUnlock()
		if active >= claims.MaxNodes {
			w.Header().Set("Content-Type", "application/json")
			w.WriteHeader(http.StatusTooManyRequests)
			_ = json.NewEncoder(w).Encode(map[string]string{
				"code":  "node_limit_exceeded",
				"error": fmt.Sprintf("已达当前套餐同时在线主机上限 (%d 台)，请先断开闲置主机或升级套餐", claims.MaxNodes),
			})
			return
		}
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
	if !isAdmin {
		nc.ownerUID = claims.UID
		nc.expiresAt = claims.Exp
	}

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

// Optional per-request correlation for encrypted message submissions only.
// Do not emit the URL, node, device, headers, plaintext nonce or message.
func messageTrace(r *http.Request) string {
	if r.Method != http.MethodPost || os.Getenv("MESHDESK_TRACE_DELIVERY") != "1" {
		return ""
	}
	parts := strings.Split(strings.TrimPrefix(r.URL.Path, "/r/"), "/")
	nonce := r.Header.Get("X-MeshDesk-Nonce")
	if len(parts) != 6 || parts[1] != "api" || parts[2] != "v1" || parts[3] != "sessions" ||
		parts[5] != "messages" || len(nonce) != 24 {
		return ""
	}
	sum := sha256.Sum256([]byte(nonce))
	return fmt.Sprintf("%x", sum[:6])
}

func (h *RelayHub) handleProxy(w http.ResponseWriter, r *http.Request) {
	trace := messageTrace(r)
	if trace != "" {
		log.Printf("[delivery] %s relay.received", trace)
	}
	rest := strings.TrimPrefix(r.URL.Path, "/r/")
	parts := strings.SplitN(rest, "/", 2)
	nodeID := parts[0]

	h.mu.RLock()
	nc, ok := h.nodes[nodeID]
	h.mu.RUnlock()
	if !ok || nc.sess.IsClosed() {
		setProxyErrorCORS(w)
		if r.Method == http.MethodOptions {
			w.WriteHeader(http.StatusNoContent)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusBadGateway)
		_ = json.NewEncoder(w).Encode(map[string]string{
			"error": fmt.Sprintf("bridge node '%s' is offline", nodeID),
		})
		return
	}
	if nc.ownerUID != "" && h.isRevoked(nc.ownerUID) {
		_ = nc.sess.Close()
		setProxyErrorCORS(w)
		if r.Method == http.MethodOptions {
			w.WriteHeader(http.StatusNoContent)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusForbidden)
		_ = json.NewEncoder(w).Encode(map[string]string{
			"code":  "token_revoked",
			"error": "该主机的官方中继凭证已被吊销",
		})
		return
	}
	if nc.expiresAt > 0 && time.Now().Unix() > nc.expiresAt {
		_ = nc.sess.Close()
		setProxyErrorCORS(w)
		if r.Method == http.MethodOptions {
			w.WriteHeader(http.StatusNoContent)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusForbidden)
		_ = json.NewEncoder(w).Encode(map[string]string{
			"code":  "token_expired",
			"error": "该主机的官方中继凭证已到期，请续费或切换自建/局域网模式",
		})
		return
	}

	select {
	case nc.sem <- struct{}{}:
		defer func() { <-nc.sem }()
	default:
		setProxyErrorCORS(w)
		if r.Method == http.MethodOptions {
			w.WriteHeader(http.StatusNoContent)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusTooManyRequests)
		_ = json.NewEncoder(w).Encode(map[string]string{
			"code":  "node_busy",
			"error": "bridge node concurrent request limit reached",
		})
		return
	}
	if r.Body != nil {
		r.Body = http.MaxBytesReader(w, r.Body, 20<<20)
	}
	if trace != "" {
		log.Printf("[delivery] %s relay.forwarding", trace)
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
	r.Body = http.MaxBytesReader(w, r.Body, 64<<10)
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

func (h *RelayHub) handleVerifyToken(w http.ResponseWriter, r *http.Request) {
	got := r.Header.Get("X-Relay-Secret")
	isAdmin, claims, errCode, authErr := h.authorizeSecretOrToken(got)
	w.Header().Set("Content-Type", "application/json")
	if authErr != nil {
		status := http.StatusUnauthorized
		if errCode == "token_expired" {
			status = http.StatusForbidden
		}
		w.WriteHeader(status)
		_ = json.NewEncoder(w).Encode(map[string]any{
			"valid": false,
			"code":  errCode,
			"error": authErr.Error(),
			"exp":   claims.Exp,
			"plan":  claims.Plan,
		})
		return
	}
	if isAdmin {
		_ = json.NewEncoder(w).Encode(map[string]any{
			"valid": true,
			"mode":  "self-host",
		})
		return
	}
	h.mu.RLock()
	active := h.activeNodesForUIDLocked(claims.UID, "")
	h.mu.RUnlock()
	_ = json.NewEncoder(w).Encode(map[string]any{
		"valid":       true,
		"mode":        "cloud",
		"uid":         claims.UID,
		"plan":        claims.Plan,
		"exp":         claims.Exp,
		"maxNodes":    claims.MaxNodes,
		"activeNodes": active,
	})
}

func (h *RelayHub) handleListNodes(w http.ResponseWriter, r *http.Request) {
	got := r.Header.Get("X-Relay-Secret")
	isAdmin, claims, errCode, authErr := h.authorizeSecretOrToken(got)
	if authErr != nil {
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusForbidden)
		_ = json.NewEncoder(w).Encode(map[string]string{"code": errCode, "error": authErr.Error()})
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
		if !isAdmin && nc.ownerUID != claims.UID {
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
