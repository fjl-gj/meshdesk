package server

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"maps"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/discovery"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/e2ee"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/relayclient"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/screenqr"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/security"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/store"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/telegrambot"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/weixinbot"
)

type ctxKey int

const (
	ctxSharedKey ctxKey = iota
	ctxDeviceID
	ctxReqAAD
)

type Server struct {
	sessionGate       sync.Mutex // serialize deletion with admission of bridge-owned sessions
	termDirs          map[string]string
	policyMu          sync.Mutex
	accessPath        string
	accessRules       map[string]string
	accessFailed      bool
	sessionAccess     sessionAccessConfig
	sessionDirs       map[string]string
	policyEpoch       uint64
	configMu          sync.Mutex
	mu                sync.RWMutex
	deviceName        string
	allowedDirs       []string
	version           string
	auth              *security.AuthManager
	replay            *security.ReplayGuard
	limiter           *security.RateLimiter
	registry          *provider.Registry
	store             *store.SessionStore
	brainDir          string
	codexIdx          *discovery.CodexIndex
	claudeIdx         *discovery.ClaudeIndex
	dshIdx            *discovery.DshIndex
	workbuddyIdx      *discovery.WorkBuddyIndex
	customACPPath     string
	gwKey             string
	gwSessPath        string
	gwSessions        map[string]gatewaySessionEntry
	gwLocks           map[string]*gatewayLock
	gwTurns           map[*detachedRun]struct{} // gateway requests waiting or running, protected by mu
	activeRuns        map[string]int
	runs              map[string]*detachedRun
	writers           map[*detachedRun]chan struct{} // overlapping workspaces, including queued writers
	recentRuns        []turnResult
	legacyTargets     map[legacyTargetKey]promptTarget // native details shown to clients without target-aware sends
	queues            map[string][]QueuedTurn
	interrupted       map[string][]QueuedTurn // display only, never eligible for execution
	queuePath         string
	queueBroken       bool
	restoring         map[string]string // session -> canonical project during Git restore, protected by mu
	events            *eventBus
	approvalHub       *approvalBroker
	termRuns          map[string]context.CancelFunc
	pairBuilder       func(mode, relayURL, nodeID string) (string, time.Time)
	pairMode          string
	pairURI           string
	pairExp           time.Time
	relayURL          string
	relaySecret       string
	nodeID            string
	listenPort        int
	portNotice        string
	launchCfgPath     string
	relayMgr          *relayclient.Manager
	relayStore        *store.RelayStore
	updatePrefix      string
	onShowWindow      func()
	onBeforeRestart   func()
	adbCache          []discovery.ADBDevice
	adbCachedAt       time.Time
	adbRefreshing     bool
	sessionsFetchMu   sync.Mutex
	sidebars          nativeOrderCache // protected by sessionsFetchMu
	sessionsCache     []discovery.SessionSummary
	sessionsAt        time.Time
	sessionsCachePath string
	sessionsFlushedAt time.Time
	syncStore         *store.SyncStore
	wxBot             *weixinbot.Manager
	tgBot             *telegrambot.Manager
	screenQRScanner   func() (*screenqr.ScanResult, error)
	localToken        string
	mux               *http.ServeMux
}

func New(
	deviceName string,
	allowedDirs []string,
	version string,
	auth *security.AuthManager,
	reg *provider.Registry,
	st *store.SessionStore,
) *Server {
	s := &Server{
		deviceName:   deviceName,
		allowedDirs:  allowedDirs,
		version:      version,
		auth:         auth,
		replay:       security.NewReplayGuard(),
		limiter:      security.NewRateLimiter(),
		registry:     reg,
		store:        st,
		brainDir:     discovery.DefaultAntigravityBrainDir(),
		codexIdx:     discovery.NewCodexIndex(""),
		claudeIdx:    discovery.NewClaudeIndex(""),
		dshIdx:       discovery.NewDshIndex(""),
		workbuddyIdx: discovery.NewWorkBuddyIndex(""),
		gwSessions:   make(map[string]gatewaySessionEntry),
		activeRuns:   make(map[string]int),
		runs:         make(map[string]*detachedRun),
		queues:       make(map[string][]QueuedTurn),
		events:       newEventBus(),
		approvalHub:  newApprovalBroker(),
		localToken:   generateLocalToken(),
		mux:          http.NewServeMux(),
	}
	provider.SetACPApprovalHandler(s.requestApproval)
	s.routes()
	return s
}

func generateLocalToken() string {
	var buf [32]byte
	_, _ = rand.Read(buf[:])
	return hex.EncodeToString(buf[:])
}

// LocalToken returns the per-process loopback control token required for /local/* API calls.
func (s *Server) LocalToken() string {
	return s.localToken
}

// ListenPort returns the active loopback HTTP listen port (default 7890).
func (s *Server) ListenPort() int {
	s.mu.RLock()
	p := s.listenPort
	s.mu.RUnlock()
	if p <= 0 {
		return 7890
	}
	return p
}

func (s *Server) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	// Handle /ui and /local/* BEFORE adding wildcard CORS headers so cross-origin
	// webpages cannot read or invoke privileged local control endpoints (SEC-01).
	if s.handleLocalRequest(w, r) {
		return
	}
	w.Header().Set("Access-Control-Allow-Origin", "*")
	w.Header().Set("Access-Control-Allow-Headers", "Content-Type, X-MeshDesk-Device, X-MeshDesk-Ts, X-MeshDesk-Nonce, X-MeshDesk-Sig, X-MeshDesk-Sig-Ver")
	w.Header().Set("Access-Control-Allow-Methods", "GET, POST, DELETE, OPTIONS")
	if r.Method == http.MethodOptions {
		w.WriteHeader(http.StatusNoContent)
		return
	}
	ip := clientIP(r)
	if s.limiter.IsBlocked(ip) {
		writePlainJSON(w, http.StatusTooManyRequests, map[string]string{"error": "too many failed attempts, try later"})
		return
	}
	if r.Method == http.MethodPost && r.URL.Path == "/api/v1/pair" {
		s.handlePair(w, r, ip)
		return
	}
	ctx, err := s.authenticate(r)
	if err != nil {
		s.limiter.RecordFailure(ip)
		writePlainJSON(w, http.StatusUnauthorized, map[string]string{"error": err.Error()})
		return
	}
	s.limiter.Reset(ip)
	s.mux.ServeHTTP(w, r.WithContext(ctx))
}

func (s *Server) authenticate(r *http.Request) (context.Context, error) {
	devID := strings.TrimSpace(r.Header.Get("X-MeshDesk-Device"))
	ts := strings.TrimSpace(r.Header.Get("X-MeshDesk-Ts"))
	nonce := strings.TrimSpace(r.Header.Get("X-MeshDesk-Nonce"))
	sig := strings.TrimSpace(r.Header.Get("X-MeshDesk-Sig"))

	key, ok := s.auth.SharedKey(devID)
	if !ok {
		return nil, fmt.Errorf("device not paired or revoked")
	}
	if err := s.replay.Check(ts, nonce); err != nil {
		return nil, err
	}
	sigVer := strings.TrimSpace(r.Header.Get("X-MeshDesk-Sig-Ver"))
	pathWithQuery := r.URL.Path
	if r.URL.RawQuery != "" {
		pathWithQuery = r.URL.Path + "?" + r.URL.RawQuery
	}
	sigPayloadV2 := fmt.Sprintf("%s\n%s\n%s\n%s", r.Method, pathWithQuery, ts, nonce)
	sigPayloadV1 := fmt.Sprintf("%s\n%s\n%s\n%s", r.Method, r.URL.Path, ts, nonce)
	validSig := e2ee.VerifyProof(key, sigPayloadV2, sig)
	if !validSig && sigVer != "2" && r.URL.RawQuery != "" {
		validSig = e2ee.VerifyProof(key, sigPayloadV1, sig)
	}
	if !validSig {
		return nil, fmt.Errorf("invalid request signature")
	}
	aad := []byte(fmt.Sprintf("%s|%s|%s|%s", devID, ts, r.Method, r.URL.Path))
	ctx := context.WithValue(r.Context(), ctxSharedKey, key)
	ctx = context.WithValue(ctx, ctxDeviceID, devID)
	ctx = context.WithValue(ctx, ctxReqAAD, aad)
	return ctx, nil
}

func (s *Server) handlePair(w http.ResponseWriter, r *http.Request, ip string) {
	r.Body = http.MaxBytesReader(w, r.Body, 1<<20)
	var body struct {
		DeviceID   string              `json:"deviceId"`
		DeviceName string              `json:"deviceName"`
		ClientPub  string              `json:"clientPub"`
		PairCode   string              `json:"pairCode"`
		Proof      string              `json:"proof"`
		Meta       security.DeviceMeta `json:"meta"`
	}
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
		s.limiter.RecordFailure(ip)
		writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid json"})
		return
	}
	dev, err := s.auth.CompletePairing(body.DeviceID, body.DeviceName, body.ClientPub, body.PairCode, body.Proof)
	if err != nil {
		s.limiter.RecordFailure(ip)
		writePlainJSON(w, http.StatusUnauthorized, map[string]string{"error": err.Error()})
		return
	}
	meta := body.Meta
	meta.LastIP = ip
	if meta.MAC == "" {
		meta.MAC = discovery.LookupMACByIP(ip)
	}
	s.auth.UpdateDeviceMeta(dev.ID, body.DeviceName, meta)
	s.limiter.Reset(ip)
	s.emitHubEvent(HubEvent{Type: "device_paired", Source: dev.ID, Title: dev.Name})
	writePlainJSON(w, http.StatusOK, map[string]any{
		"paired":     true,
		"deviceId":   dev.ID,
		"bridgeName": s.deviceName,
		"version":    s.version,
	})
}

func (s *Server) routes() {
	s.mux.HandleFunc("GET /health", s.handleHealth)
	s.mux.HandleFunc("GET /api/v1/diagnostics", s.handleDiagnosticsE2EE)
	s.mux.HandleFunc("GET /api/v1/events", s.handleEventsE2EE)
	s.mux.HandleFunc("GET /api/v1/approvals", s.handleListApprovals)
	s.mux.HandleFunc("POST /api/v1/approvals/{id}/decide", s.handleDecideApproval)
	s.mux.HandleFunc("POST /api/v1/terminal/exec", s.handleTerminalExec)
	s.mux.HandleFunc("POST /api/v1/terminal/cancel", s.handleTerminalCancel)
	s.mux.HandleFunc("GET /api/v1/providers", s.handleProviders)
	s.mux.HandleFunc("GET /api/v1/sessions", s.handleListSessions)
	s.mux.HandleFunc("POST /api/v1/sessions", s.handleCreateSession)
	s.mux.HandleFunc("GET /api/v1/sessions/{id}", s.sessionEndpoint("", s.handleGetSession))
	s.mux.HandleFunc("DELETE /api/v1/sessions/{id}", s.sessionEndpoint("", s.handleDeleteSession))
	s.mux.HandleFunc("POST /api/v1/sessions/{id}/messages", s.sessionEndpoint("messages", s.handleSendMessage))
	s.mux.HandleFunc("GET /api/v1/sessions/{id}/stream", s.sessionEndpoint("stream", s.handleStreamSession))
	s.mux.HandleFunc("DELETE /api/v1/sessions/{id}/queue", s.sessionEndpoint("queue", s.handleDeleteQueue))
	s.mux.HandleFunc("POST /api/v1/sessions/{id}/queue/flush", s.sessionEndpoint("queue/flush", s.handleFlushQueue))
	s.mux.HandleFunc("POST /api/v1/sessions/{id}/cancel", s.sessionEndpoint("cancel", s.handleCancelSession))
	s.mux.HandleFunc("POST /api/v1/sessions/{id}/artifact", s.sessionEndpoint("artifact", s.handleReadArtifact))
	s.mux.HandleFunc("POST /api/v1/sessions/{id}/upload", s.sessionEndpoint("upload", s.handleUploadAttachment))
	s.mux.HandleFunc("GET /api/v1/sessions/{id}/git/status", s.sessionEndpoint("git/status", s.handleSessionGitStatus))
	s.mux.HandleFunc("POST /api/v1/sessions/{id}/git/diff", s.sessionEndpoint("git/diff", s.handleSessionGitDiff))
	s.mux.HandleFunc("POST /api/v1/sessions/{id}/git/discard", s.sessionEndpoint("git/discard", s.handleSessionGitDiscard))
	s.mux.HandleFunc("POST /api/v1/sessions/{id}/git/commit", s.sessionEndpoint("git/commit", s.handleSessionGitCommit))
	s.mux.HandleFunc("GET /api/v1/relays", s.handleListRelaysE2EE)
	s.mux.HandleFunc("POST /api/v1/device/meta", s.handleReportDeviceMeta)
	s.mux.HandleFunc("GET /api/v1/sync", s.handleGetSyncE2EE)
	s.mux.HandleFunc("PUT /api/v1/sync", s.handlePutSyncE2EE)
	s.mux.HandleFunc("POST /api/v1/cache/flush", s.handleFlushCacheE2EE)
	s.mux.HandleFunc("POST /api/v1/preview/http", s.handlePreviewHTTP)
	s.mux.HandleFunc("POST /api/v1/screen/qr-scan", s.handleScreenQRScanE2EE)
	s.mux.HandleFunc("GET /api/v1/weixin/status", s.handleWeixinStatusE2EE)
	s.mux.HandleFunc("POST /api/v1/weixin/qr", s.handleWeixinStartQRE2EE)
	s.mux.HandleFunc("POST /api/v1/weixin/disconnect", s.handleWeixinDisconnectE2EE)
}

func (s *Server) handleReportDeviceMeta(w http.ResponseWriter, r *http.Request) {
	devID, _ := r.Context().Value(ctxDeviceID).(string)
	var body struct {
		Name string              `json:"name"`
		Meta security.DeviceMeta `json:"meta"`
	}
	if err := readEncryptedJSON(r, &body); err != nil {
		writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}
	ip := clientIP(r)
	body.Meta.LastIP = ip
	if body.Meta.MAC == "" {
		body.Meta.MAC = discovery.LookupMACByIP(ip)
	}
	s.auth.UpdateDeviceMeta(devID, body.Name, body.Meta)
	writeEncryptedJSON(w, r, http.StatusOK, map[string]any{"ok": true})
}

func (s *Server) SetListenPort(port int) {
	if port > 0 && port <= 65535 {
		s.mu.Lock()
		s.listenPort = port
		s.mu.Unlock()
	}
}

func (s *Server) SetPortNotice(msg string) {
	s.mu.Lock()
	s.portNotice = strings.TrimSpace(msg)
	s.mu.Unlock()
}

func (s *Server) currentRelayEndpoint() string {
	s.mu.RLock()
	rURL, nID := strings.TrimSpace(s.relayURL), strings.TrimSpace(s.nodeID)
	s.mu.RUnlock()
	if rURL == "" || nID == "" {
		return ""
	}
	return strings.TrimRight(rURL, "/") + "/r/" + nID
}

func (s *Server) allRelayEndpoints() []string {
	var out []string
	seen := make(map[string]bool)
	add := func(rawURL, node string) {
		u := strings.TrimRight(strings.TrimSpace(rawURL), "/")
		n := strings.TrimSpace(node)
		if u == "" || n == "" {
			return
		}
		ep := u + "/r/" + n
		if !seen[ep] {
			seen[ep] = true
			out = append(out, ep)
		}
	}
	s.mu.RLock()
	curURL, curNode, rs := s.relayURL, s.nodeID, s.relayStore
	s.mu.RUnlock()
	add(curURL, curNode)
	if rs != nil {
		_, items := rs.List()
		for _, it := range items {
			nid := strings.TrimSpace(it.NodeID)
			if nid == "" {
				nid = curNode
			}
			add(it.URL, nid)
		}
	}
	if len(out) > 4 {
		out = out[:4]
	}
	return out
}

func (s *Server) detectLANEndpoints() []string {
	s.mu.RLock()
	port := s.listenPort
	s.mu.RUnlock()
	if port <= 0 {
		port = 7890
	}
	ifaces, err := net.Interfaces()
	if err != nil {
		return nil
	}
	var preferred, secondary []string
	seen := make(map[string]bool)
	for _, iface := range ifaces {
		if iface.Flags&net.FlagUp == 0 || iface.Flags&net.FlagLoopback != 0 {
			continue
		}
		lname := strings.ToLower(iface.Name)
		if strings.Contains(lname, "clash") || strings.Contains(lname, "mihomo") ||
			strings.Contains(lname, "tun") || strings.Contains(lname, "vethernet") ||
			strings.Contains(lname, "wsl") || strings.Contains(lname, "docker") {
			continue
		}
		addrs, _ := iface.Addrs()
		for _, a := range addrs {
			ipnet, ok := a.(*net.IPNet)
			if !ok || ipnet.IP.IsLoopback() {
				continue
			}
			v4 := ipnet.IP.To4()
			if v4 == nil {
				continue
			}
			if (v4[0] == 198 && (v4[1] == 18 || v4[1] == 19)) || (v4[0] == 169 && v4[1] == 254) {
				continue
			}
			ep := fmt.Sprintf("http://%s:%d", v4.String(), port)
			if seen[ep] {
				continue
			}
			seen[ep] = true
			if v4[0] == 192 && v4[1] == 168 {
				preferred = append(preferred, ep)
			} else if v4[0] == 10 || (v4[0] == 172 && v4[1] >= 16 && v4[1] <= 31) {
				secondary = append(secondary, ep)
			}
		}
	}
	out := append(preferred, secondary...)
	if len(out) > 3 {
		out = out[:3]
	}
	return out
}

func (s *Server) handleHealth(w http.ResponseWriter, r *http.Request) {
	dirs := s.visibleDirs(chat)
	extras := s.autoSessionDirs()
	defDir := ""
	if len(dirs) > 0 {
		defDir = dirs[0]
	}
	payload := map[string]any{
		"status":         "ok",
		"e2ee":           true,
		"deviceName":     s.deviceName,
		"defaultWorkdir": defDir,
		"allowedDirs":    append(dirs, extras...),
		"version":        s.version,
		"providers":      s.registry.ListEnabledInfo(),
	}
	if s.auth != nil {
		payload["hostId"] = s.auth.PublicKeyB64()
	}
	if lans := s.detectLANEndpoints(); len(lans) > 0 {
		payload["lanEndpoints"] = lans
	}
	if relayEp := s.currentRelayEndpoint(); relayEp != "" {
		payload["relayEndpoint"] = relayEp
	}
	if relayEps := s.allRelayEndpoints(); len(relayEps) > 0 {
		payload["relayEndpoints"] = relayEps
	}
	writeEncryptedJSON(w, r, http.StatusOK, payload)
}

func (s *Server) handleProviders(w http.ResponseWriter, r *http.Request) {
	writeEncryptedJSON(w, r, http.StatusOK, map[string]any{
		"providers": s.registry.ListEnabledInfo(),
	})
}

func clientIP(r *http.Request) string {
	// Only trust relay-rewritten proxy headers when entering via the Yamux relay.
	if strings.EqualFold(r.Host, "bridge.local") {
		if xri := strings.TrimSpace(r.Header.Get("X-Real-IP")); xri != "" {
			if parsed := net.ParseIP(xri); parsed != nil {
				return parsed.String()
			}
		}
		if fwd := strings.TrimSpace(r.Header.Get("X-Forwarded-For")); fwd != "" {
			parts := strings.Split(fwd, ",")
			for i := len(parts) - 1; i >= 0; i-- {
				cand := strings.TrimSpace(parts[i])
				if parsed := net.ParseIP(cand); parsed != nil {
					return parsed.String()
				}
			}
		}
	}
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		return r.RemoteAddr
	}
	return host
}

func writePlainJSON(w http.ResponseWriter, status int, payload any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(payload)
}

func (s *Server) currentPairURI() string {
	s.mu.RLock()
	uri, exp, mode := s.pairURI, s.pairExp, s.pairMode
	s.mu.RUnlock()
	if uri != "" && time.Now().Before(exp) {
		return uri
	}
	u, _ := s.refreshPairURI(mode)
	return u
}

func (s *Server) refreshPairURI(mode string) (string, time.Time) {
	if s.pairBuilder == nil {
		return "", time.Time{}
	}
	s.mu.RLock()
	rURL, nodeID, curMode := s.relayURL, s.nodeID, s.pairMode
	s.mu.RUnlock()
	if mode != "lan" && mode != "relay" {
		mode = curMode
	}
	if mode == "" {
		if rURL != "" {
			mode = "relay"
		} else {
			mode = "lan"
		}
	}
	if mode == "relay" && rURL == "" {
		mode = "lan"
	}
	u, exp := s.pairBuilder(mode, rURL, nodeID)
	s.mu.Lock()
	s.pairMode, s.pairURI, s.pairExp = mode, u, exp
	s.mu.Unlock()
	return u, exp
}

func (s *Server) getAllowedDirs() []string {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return append([]string(nil), s.allowedDirs...)
}

func (s *Server) addAllowedDir(dir string) bool {
	s.policyMu.Lock()
	defer s.policyMu.Unlock()
	s.mu.Lock()
	for _, existing := range s.allowedDirs {
		if strings.EqualFold(existing, dir) {
			s.mu.Unlock()
			return false
		}
	}
	s.allowedDirs = append(s.allowedDirs, dir)
	s.mu.Unlock()
	s.persistLaunchConfig()
	s.accessChanged()
	return true
}

func (s *Server) removeAllowedDir(dir string) bool {
	s.policyMu.Lock()
	defer s.policyMu.Unlock()
	s.mu.Lock()
	if len(s.allowedDirs) <= 1 {
		s.mu.Unlock()
		return false
	}
	out := make([]string, 0, len(s.allowedDirs))
	removed := false
	for _, existing := range s.allowedDirs {
		if strings.EqualFold(existing, dir) {
			removed = true
			continue
		}
		out = append(out, existing)
	}
	if !removed || len(out) == 0 {
		s.mu.Unlock()
		return false
	}
	// Removing an explicit workspace must not re-open it through discovery.
	cfg := s.sessionAccess
	s.mu.Unlock()
	cfg.Excluded = maps.Clone(cfg.Excluded)
	if cfg.Excluded == nil {
		cfg.Excluded = make(map[string]bool)
	}
	cfg.Excluded[pathKey(canonicalDir(dir))] = true
	if err := s.saveSessionAccess(cfg); err != nil {
		return false
	}
	s.mu.Lock()
	s.allowedDirs = out
	s.mu.Unlock()
	s.persistLaunchConfig()
	s.accessChanged()
	return true
}

func (s *Server) persistLaunchConfig() {
	s.configMu.Lock()
	defer s.configMu.Unlock()
	s.mu.RLock()
	cfgPath := s.launchCfgPath
	relayURL, relaySec, nodeID := s.relayURL, s.relaySecret, s.nodeID
	allowJoined := strings.Join(s.allowedDirs, ",")
	s.mu.RUnlock()
	if cfgPath == "" {
		return
	}
	_ = os.MkdirAll(filepath.Dir(cfgPath), 0o700)
	cfg := map[string]any{}
	if data, e := os.ReadFile(cfgPath); e == nil {
		if json.Unmarshal(data, &cfg) != nil || cfg == nil {
			return
		}
	}
	cfg["relay"], cfg["secret"], cfg["allowDir"], cfg["node"] = relayURL, relaySec, allowJoined, nodeID
	if raw, err := json.MarshalIndent(cfg, "", "  "); err == nil {
		_ = os.WriteFile(cfgPath, raw, 0o600)
	}
}
