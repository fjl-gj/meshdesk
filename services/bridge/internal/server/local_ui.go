package server

import (
	"crypto/subtle"
	"embed"
	"encoding/json"
	"net"
	"net/http"
	"net/url"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/discovery"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/security"
	qrcode "github.com/skip2/go-qrcode"
)

//go:embed ui_assets
var uiAssetsFS embed.FS

// UIAssets exposes the embedded Web UI assets for desktop Wails shell reuse.
func UIAssets() embed.FS {
	return uiAssetsFS
}

func isLoopbackHostHeader(rawHost string) bool {
	h := strings.TrimSpace(rawHost)
	if h == "" {
		return true
	}
	if host, _, err := net.SplitHostPort(h); err == nil {
		h = host
	}
	h = strings.ToLower(strings.Trim(h, "[]"))
	return h == "127.0.0.1" || h == "localhost" || h == "::1" || h == "wails.localhost"
}

func isWailsOrigin(raw string) bool {
	u, err := url.Parse(strings.TrimSpace(raw))
	if err != nil {
		return false
	}
	scheme := strings.ToLower(u.Scheme)
	if scheme != "http" && scheme != "https" && scheme != "wails" {
		return false
	}
	h := strings.ToLower(strings.Trim(u.Hostname(), "[]"))
	return h == "wails.localhost" || (scheme == "wails" && h == "wails")
}

func isLoopbackLocal(r *http.Request) bool {
	if r.Host == "bridge.local" || r.Header.Get("X-Forwarded-For") != "" {
		return false
	}
	if !isLoopbackHostHeader(r.Host) {
		return false
	}
	if origin := strings.TrimSpace(r.Header.Get("Origin")); origin != "" && !isAllowedLocalOrigin(origin) && !isWailsOrigin(origin) {
		return false
	}
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		host = r.RemoteAddr
	}
	ip := net.ParseIP(host)
	return ip != nil && ip.IsLoopback()
}

func (s *Server) checkLocalToken(r *http.Request, allowQuery bool) bool {
	expected := s.localToken
	if expected == "" {
		return true
	}
	got := strings.TrimSpace(r.Header.Get("X-MeshDesk-Local-Token"))
	if got == "" && allowQuery {
		got = strings.TrimSpace(r.URL.Query().Get("token"))
	}
	return len(got) == len(expected) && subtle.ConstantTimeCompare([]byte(got), []byte(expected)) == 1
}

func (s *Server) serveLocalIndexHTML(w http.ResponseWriter) {
	data, err := uiAssetsFS.ReadFile("ui_assets/index.html")
	if err != nil {
		http.NotFound(w, nil)
		return
	}
	meta := `<meta name="meshdesk-local-token" content="` + s.localToken + `">`
	html := strings.Replace(string(data), "</head>", "  "+meta+"\n</head>", 1)
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("X-Frame-Options", "DENY")
	_, _ = w.Write([]byte(html))
}

func (s *Server) SetPairURIBuilder(fn func(mode, relayURL, nodeID string) (string, time.Time)) {
	s.pairBuilder = fn
}

func (s *Server) SetUpdatePrefix(prefix string) {
	if strings.TrimSpace(prefix) != "" {
		s.mu.Lock()
		s.updatePrefix = strings.TrimSpace(prefix)
		s.mu.Unlock()
	}
}

func (s *Server) SetShowWindowHandler(fn func()) {
	s.mu.Lock()
	s.onShowWindow = fn
	s.mu.Unlock()
}

func (s *Server) SetBeforeRestartHandler(fn func()) {
	s.mu.Lock()
	s.onBeforeRestart = fn
	s.mu.Unlock()
}

func (s *Server) runBeforeRestart() {
	s.mu.RLock()
	fn := s.onBeforeRestart
	s.mu.RUnlock()
	if fn != nil {
		fn()
	}
}

func (s *Server) handleLocalRequest(w http.ResponseWriter, r *http.Request) bool {
	p := r.URL.Path
	if p != "/ui" && !strings.HasPrefix(p, "/local/") {
		return false
	}
	if !isLoopbackLocal(r) {
		writePlainJSON(w, http.StatusForbidden, map[string]string{"error": "local loopback only"})
		return true
	}
	isGateway := strings.HasPrefix(p, "/local/v1/")
	wailsOrigin := ""
	if !isGateway {
		if orig := strings.TrimSpace(r.Header.Get("Origin")); isWailsOrigin(orig) {
			wailsOrigin = orig
			w.Header().Set("Access-Control-Allow-Origin", orig)
			w.Header().Set("Access-Control-Allow-Methods", "GET, POST, PUT, DELETE, OPTIONS")
			w.Header().Set("Access-Control-Allow-Headers", "Content-Type, X-MeshDesk-Local-Token")
			w.Header().Set("Vary", "Origin")
		}
	}
	if r.Method == http.MethodOptions {
		if isGateway {
			writeGatewayCORS(w, r)
		}
		w.WriteHeader(http.StatusNoContent)
		return true
	}
	if !isGateway && wailsOrigin == "" && strings.EqualFold(strings.TrimSpace(r.Header.Get("Sec-Fetch-Site")), "cross-site") {
		writePlainJSON(w, http.StatusForbidden, map[string]string{"error": "cross-site request blocked"})
		return true
	}
	if r.Body != nil {
		limit := int64(1 << 20)
		if isGateway {
			limit = 4 << 20
		}
		r.Body = http.MaxBytesReader(w, r.Body, limit)
	}
	tokenExempt := (p == "/ui" && r.Method == http.MethodGet) ||
		(strings.HasPrefix(p, "/local/ui/") && r.Method == http.MethodGet) ||
		isGateway ||
		(p == "/local/window/show" && r.Method == http.MethodPost)
	if !tokenExempt {
		allowQuery := (p == "/local/events" ||
			p == "/local/qr.png" ||
			p == "/local/weixin/qr.png" ||
			(strings.HasPrefix(p, "/local/sessions/") && strings.HasSuffix(p, "/stream"))) &&
			r.Method == http.MethodGet
		if !s.checkLocalToken(r, allowQuery) {
			writePlainJSON(w, http.StatusForbidden, map[string]string{"error": "missing or invalid local session token"})
			return true
		}
	}
	switch {
	case p == "/ui" && r.Method == http.MethodGet:
		s.serveLocalIndexHTML(w)
	case p == "/local/ui/style.css" && r.Method == http.MethodGet:
		serveEmbedded(w, r, "ui_assets/style.css", "text/css; charset=utf-8", "no-store")
	case p == "/local/ui/app.js" && r.Method == http.MethodGet:
		serveEmbedded(w, r, "ui_assets/app.js", "application/javascript; charset=utf-8", "no-store")
	case p == "/local/ui/i18n.js" && r.Method == http.MethodGet:
		serveEmbedded(w, r, "ui_assets/i18n.js", "application/javascript; charset=utf-8", "no-store")
	case p == "/local/ui/sessions_ui.js" && r.Method == http.MethodGet:
		serveEmbedded(w, r, "ui_assets/sessions_ui.js", "application/javascript; charset=utf-8", "no-store")
	case p == "/local/ui/agents_ui.js" && r.Method == http.MethodGet:
		serveEmbedded(w, r, "ui_assets/agents_ui.js", "application/javascript; charset=utf-8", "no-store")
	case p == "/local/ui/account_ui.js" && r.Method == http.MethodGet:
		serveEmbedded(w, r, "ui_assets/account_ui.js", "application/javascript; charset=utf-8", "no-store")
	case p == "/local/ui/workbench_ui.js" && r.Method == http.MethodGet:
		serveEmbedded(w, r, "ui_assets/workbench_ui.js", "application/javascript; charset=utf-8", "no-store")
	case p == "/local/ui/telegram_ui.js" && r.Method == http.MethodGet:
		serveEmbedded(w, r, "ui_assets/telegram_ui.js", "application/javascript; charset=utf-8", "no-store")
	case strings.HasPrefix(p, "/local/telegram/"):
		s.handleLocalTelegram(w, r)
	case p == "/local/ui/weixin_ui.js" && r.Method == http.MethodGet:
		serveEmbedded(w, r, "ui_assets/weixin_ui.js", "application/javascript; charset=utf-8", "no-store")
	case p == "/local/ui/favicon.png" && r.Method == http.MethodGet:
		serveEmbedded(w, r, "ui_assets/favicon.png", "image/png", "public, max-age=86400")
	case p == "/local/ui/brand-studio.svg" && r.Method == http.MethodGet:
		serveEmbedded(w, r, "ui_assets/brand-studio.svg", "image/svg+xml; charset=utf-8", "public, max-age=86400")
	case p == "/local/events" && r.Method == http.MethodGet:
		s.handleLocalEvents(w, r)
	case p == "/local/approvals" && r.Method == http.MethodGet:
		s.handleLocalListApprovals(w)
	case strings.HasPrefix(p, "/local/approvals/") && strings.HasSuffix(p, "/decide") && r.Method == http.MethodPost:
		id := strings.TrimSuffix(strings.TrimPrefix(p, "/local/approvals/"), "/decide")
		s.handleLocalDecideApproval(w, r, id)
	case strings.HasPrefix(p, "/local/sessions"):
		s.handleLocalSessionsRoute(w, r)
	case strings.HasPrefix(p, "/local/account/"):
		s.handleLocalAccountRoute(w, r)
	case strings.HasPrefix(p, "/local/weixin/"):
		s.handleLocalWeixinRoute(w, r)
	case p == "/local/keep-awake" && (r.Method == http.MethodGet || r.Method == http.MethodPost):
		s.handleLocalKeepAwake(w, r)
	case p == "/local/git/worktrees":
		s.handleLocalWorktrees(w, r)
	case p == "/local/terminal/exec" && r.Method == http.MethodPost:
		s.handleLocalTerminalExec(w, r)
	case p == "/local/terminal/cancel" && r.Method == http.MethodPost:
		s.handleLocalTerminalCancel(w, r)
	case strings.HasPrefix(p, "/local/ui/brands/") && r.Method == http.MethodGet:
		name := filepath.Base(strings.TrimPrefix(p, "/local/ui/brands/"))
		if strings.HasSuffix(name, ".svg") && name != ".svg" {
			serveEmbedded(w, r, "ui_assets/brands/"+name, "image/svg+xml; charset=utf-8", "public, max-age=86400")
			return true
		}
		http.NotFound(w, r)
	case strings.HasPrefix(p, "/local/ui/fonts/") && r.Method == http.MethodGet:
		name := filepath.Base(p)
		ct := "font/woff2"
		if strings.HasSuffix(name, ".ttf") {
			ct = "font/ttf"
		}
		serveEmbedded(w, r, "ui_assets/fonts/"+name, ct, "public, max-age=31536000, immutable")
	case strings.HasPrefix(p, "/local/v1/") && r.Method == http.MethodOptions:
		writeGatewayCORS(w, r)
		w.WriteHeader(http.StatusNoContent)
	case p == "/local/v1/models" && r.Method == http.MethodGet:
		s.handleOpenAIModels(w, r)
	case p == "/local/v1/chat/completions" && r.Method == http.MethodPost:
		s.handleOpenAIChatCompletions(w, r)
	case p == "/local/providers/start" && r.Method == http.MethodPost:
		s.handleLocalProviderStart(w, r)
	case p == "/local/providers/stop" && r.Method == http.MethodPost:
		s.handleLocalProviderStop(w, r)
	case p == "/local/providers/terminal" && r.Method == http.MethodPost:
		s.handleLocalProviderTerminal(w, r)
	case p == "/local/providers/env" && r.Method == http.MethodGet:
		s.handleLocalProviderEnv(w, r)
	case p == "/local/providers/refresh" && r.Method == http.MethodPost:
		s.handleLocalProviderRefresh(w, r)
	case p == "/local/providers/updates" && r.Method == http.MethodGet:
		s.handleLocalProviderUpdates(w, r)
	case p == "/local/providers/install" && r.Method == http.MethodPost:
		s.handleLocalProviderInstall(w, r)
	case p == "/local/providers/runtime-dir" && r.Method == http.MethodPost:
		s.handleLocalSetRuntimeDir(w, r)
	case p == "/local/providers/prefs" && r.Method == http.MethodPost:
		s.handleLocalProviderPrefs(w, r)
	case p == "/local/acp-agents" && r.Method == http.MethodGet:
		s.handleLocalListCustomACP(w, r)
	case p == "/local/acp-agents" && r.Method == http.MethodPost:
		s.handleLocalSaveCustomACP(w, r)
	case strings.HasPrefix(p, "/local/acp-agents/") && r.Method == http.MethodDelete:
		s.handleLocalDeleteCustomACP(w, r, strings.TrimPrefix(p, "/local/acp-agents/"))
	case p == "/local/state" && r.Method == http.MethodGet:
		if r.URL.Query().Get("refresh") == "1" {
			provider.ClearBinaryCache()
		}
		s.handleLocalState(w)
	case p == "/local/devices" && r.Method == http.MethodGet:
		s.handleLocalDevices(w)
	case p == "/local/sync" && r.Method == http.MethodGet:
		s.handleLocalGetSync(w)
	case p == "/local/sync" && r.Method == http.MethodPut:
		s.handleLocalPutSync(w, r)
	case p == "/local/cache/flush" && r.Method == http.MethodPost:
		s.handleLocalFlushCache(w)
	case p == "/local/logs" && r.Method == http.MethodGet:
		s.handleLocalLogs(w)
	case p == "/local/update/check" && r.Method == http.MethodGet:
		s.handleLocalUpdateCheck(w, r)
	case p == "/local/update/bridge" && r.Method == http.MethodPost:
		s.handleLocalUpdateBridge(w, r)
	case p == "/local/update/relay" && r.Method == http.MethodPost:
		s.handleLocalUpdateRelay(w, r)
	case p == "/local/relays" && r.Method == http.MethodGet:
		s.handleLocalRelaysList(w)
	case p == "/local/relays" && r.Method == http.MethodPost:
		s.handleLocalRelaysUpsert(w, r)
	case p == "/local/relays" && r.Method == http.MethodDelete:
		s.handleLocalRelaysDelete(w, r)
	case p == "/local/relays/activate" && r.Method == http.MethodPost:
		s.handleLocalRelaysActivate(w, r)
	case p == "/local/relays/probe" && r.Method == http.MethodPost:
		s.handleLocalRelaysProbe(w, r)
	case p == "/local/relays/ssh/pubkey" && r.Method == http.MethodGet:
		s.handleLocalRelaySSHPubKey(w, r)
	case p == "/local/relays/ssh/keygen" && r.Method == http.MethodPost:
		s.handleLocalRelaySSHKeygen(w, r)
	case p == "/local/relays/ssh/setup-key" && r.Method == http.MethodPost:
		s.handleLocalRelaySSHSetupKey(w, r)
	case p == "/local/relays/ssh/exec" && r.Method == http.MethodPost:
		s.handleLocalRelaySSHExec(w, r)
	case p == "/local/window/show" && r.Method == http.MethodPost:
		s.mu.RLock()
		fn := s.onShowWindow
		s.mu.RUnlock()
		if fn != nil {
			go fn()
		}
		writePlainJSON(w, http.StatusOK, map[string]bool{"ok": true})
	case p == "/local/pair/refresh" && r.Method == http.MethodPost:
		var body struct {
			Mode string `json:"mode"`
		}
		_ = json.NewDecoder(r.Body).Decode(&body)
		uri, exp := s.refreshPairURI(body.Mode)
		s.mu.RLock()
		pm := s.pairMode
		s.mu.RUnlock()
		writePlainJSON(w, http.StatusOK, map[string]any{"pairUri": uri, "pairMode": pm, "expiresUnixMs": exp.UnixMilli()})
	case p == "/local/qr.png" && r.Method == http.MethodGet:
		png, err := qrcode.Encode(s.currentPairURI(), qrcode.Medium, 280)
		if err != nil {
			http.Error(w, "qr error", http.StatusInternalServerError)
			return true
		}
		w.Header().Set("Content-Type", "image/png")
		w.Header().Set("Cache-Control", "no-store")
		_, _ = w.Write(png)
	case p == "/local/devices/revoke" && r.Method == http.MethodPost:
		var body struct {
			DeviceID string `json:"deviceId"`
		}
		if json.NewDecoder(r.Body).Decode(&body) == nil && body.DeviceID != "" {
			s.auth.Revoke(body.DeviceID)
			s.revokeDeviceTasks(body.DeviceID)
		}
		writePlainJSON(w, http.StatusOK, map[string]bool{"ok": true})
	case p == "/local/session-access" && r.Method == http.MethodPost:
		s.handleSessionAccess(w, r)
	case p == "/local/project-access" && r.Method == http.MethodPost:
		s.handleProjectAccess(w, r)
	case p == "/local/allow-dirs" && r.Method == http.MethodPost:
		var body struct {
			Dir string `json:"dir"`
		}
		if json.NewDecoder(r.Body).Decode(&body) == nil && strings.TrimSpace(body.Dir) != "" {
			if abs, err := filepath.Abs(strings.TrimSpace(body.Dir)); err == nil {
				s.addAllowedDir(abs)
			}
		}
		writePlainJSON(w, http.StatusOK, map[string]any{"allowedDirs": s.getAllowedDirs()})
	case p == "/local/allow-dirs" && r.Method == http.MethodDelete:
		var body struct {
			Dir string `json:"dir"`
		}
		removed := false
		if json.NewDecoder(r.Body).Decode(&body) == nil && strings.TrimSpace(body.Dir) != "" {
			removed = s.removeAllowedDir(strings.TrimSpace(body.Dir))
		}
		resp := map[string]any{"ok": removed, "allowedDirs": s.getAllowedDirs()}
		if !removed {
			resp["error"] = "至少需保留一个允许目录"
		}
		writePlainJSON(w, http.StatusOK, resp)
	case p == "/local/port" && r.Method == http.MethodPost:
		var body struct {
			Port int `json:"port"`
		}
		if json.NewDecoder(r.Body).Decode(&body) != nil || body.Port < 1024 || body.Port > 65535 {
			writePlainJSON(w, http.StatusBadRequest, map[string]any{"ok": false, "error": "端口必须在 1024-65535 之间"})
			return true
		}
		if err := s.savePreferredListenPort(body.Port); err != nil {
			writePlainJSON(w, http.StatusInternalServerError, map[string]any{"ok": false, "error": err.Error()})
			return true
		}
		writePlainJSON(w, http.StatusOK, map[string]any{"ok": true, "port": body.Port})
	default:
		http.NotFound(w, r)
	}
	return true
}

func serveEmbedded(w http.ResponseWriter, r *http.Request, path, mime, cacheControl string) {
	data, err := uiAssetsFS.ReadFile(path)
	if err != nil {
		http.NotFound(w, r)
		return
	}
	w.Header().Set("Content-Type", mime)
	if cacheControl != "" {
		w.Header().Set("Cache-Control", cacheControl)
	}
	_, _ = w.Write(data)
}

func (s *Server) cachedADBDevices() []discovery.ADBDevice {
	s.mu.RLock()
	if time.Since(s.adbCachedAt) < 15*time.Second {
		out := append([]discovery.ADBDevice(nil), s.adbCache...)
		s.mu.RUnlock()
		return out
	}
	s.mu.RUnlock()

	fresh := discovery.ListADBDevices()
	s.mu.Lock()
	s.adbCache = fresh
	s.adbCachedAt = time.Now()
	s.mu.Unlock()
	return fresh
}

func (s *Server) cachedADBDevicesFast() []discovery.ADBDevice {
	s.mu.Lock()
	out := append([]discovery.ADBDevice(nil), s.adbCache...)
	stale := s.adbCachedAt.IsZero() || time.Since(s.adbCachedAt) >= 15*time.Second
	if stale && !s.adbRefreshing {
		s.adbRefreshing = true
		go func() {
			fresh := discovery.ListADBDevices()
			s.mu.Lock()
			s.adbCache = fresh
			s.adbCachedAt = time.Now()
			s.adbRefreshing = false
			s.mu.Unlock()
		}()
	}
	s.mu.Unlock()
	return out
}

func attachADBSerials(devs []*security.PairedDevice, adbList []discovery.ADBDevice) []*security.PairedDevice {
	for _, d := range devs {
		if d.Meta.ADBSerial == "" && (d.Meta.Model != "" || d.Meta.Device != "") {
			for _, a := range adbList {
				if (d.Meta.Model != "" && strings.EqualFold(a.Model, d.Meta.Model)) ||
					(d.Meta.Device != "" && strings.EqualFold(a.Device, d.Meta.Device)) {
					d.Meta.ADBSerial = a.Serial
					break
				}
			}
		}
	}
	return devs
}

func (s *Server) handleLocalDevices(w http.ResponseWriter) {
	adbList := s.cachedADBDevicesFast()
	devs := attachADBSerials(s.auth.ListDevices(), adbList)
	writePlainJSON(w, http.StatusOK, map[string]any{
		"devices":    devs,
		"adbDevices": adbList,
	})
}

func (s *Server) handleLocalState(w http.ResponseWriter) {
	uri := s.currentPairURI()
	var (
		sessions []discovery.SessionSummary
		adbList  []discovery.ADBDevice
		wg       sync.WaitGroup
	)
	wg.Add(2)
	go func() {
		defer wg.Done()
		sessions = s.visibleSessions(s.listMergedSessions())
	}()
	go func() {
		defer wg.Done()
		adbList = s.cachedADBDevices()
	}()
	wg.Wait()
	counts := map[string]int{
		"antigravity": 0,
		"codex":       0,
		"dsh":         0,
		"workbuddy":   0,
		"claude":      0,
	}
	projSets := map[string]map[string]struct{}{}
	for _, sess := range sessions {
		counts[sess.ProviderID]++
		pn := strings.TrimSpace(sess.ProjectName)
		if pn != "" && pn != "未分组" && pn != "默认工作区" {
			if projSets[sess.ProviderID] == nil {
				projSets[sess.ProviderID] = map[string]struct{}{}
			}
			projSets[sess.ProviderID][pn] = struct{}{}
		}
	}
	projectCounts := map[string]int{}
	for pid, set := range projSets {
		projectCounts[pid] = len(set)
	}
	agyCnt := counts["antigravity"]
	cdxCnt := counts["codex"]
	devs := attachADBSerials(s.auth.ListDevices(), adbList)
	s.mu.RLock()
	pm, rURL, nodeID, exp := s.pairMode, s.relayURL, s.nodeID, s.pairExp
	lPort, pNotice := s.listenPort, s.portNotice
	s.mu.RUnlock()
	if lPort <= 0 {
		lPort = 7890
	}
	writePlainJSON(w, http.StatusOK, map[string]any{
		"deviceName":        s.deviceName,
		"version":           s.version,
		"listenPort":        lPort,
		"portNotice":        pNotice,
		"providers":         s.registry.ListInfo(),
		"allowedDirs":       s.getAllowedDirs(),
		"projectAccess":     s.accessByDir(),
		"sessionAccess":     s.sessionAccessMode(),
		"autoSessionDirs":   s.autoSessionDirs(),
		"devices":           devs,
		"adbDevices":        adbList,
		"pairUri":           uri,
		"pairMode":          pm,
		"relayUrl":          rURL,
		"nodeId":            nodeID,
		"expiresUnixMs":     exp.UnixMilli(),
		"agySessionCount":   agyCnt,
		"codexSessionCount": cdxCnt,
		"sessionCounts":     counts,
		"projectCounts":     projectCounts,
		"gatewayKey":        s.getGatewayKey(),
	})
}
