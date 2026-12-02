package server

import (
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/relayclient"
)

func (s *Server) SetRelayManager(mgr *relayclient.Manager, nodeID, cfgPath string) {
	s.mu.Lock()
	s.relayMgr = mgr
	s.nodeID = strings.TrimSpace(nodeID)
	s.launchCfgPath = cfgPath
	s.mu.Unlock()
}

func (s *Server) handleLocalRelayStatus(w http.ResponseWriter) {
	s.mu.RLock()
	rURL, rSec, nodeID, mgr := s.relayURL, s.relaySecret, s.nodeID, s.relayMgr
	s.mu.RUnlock()

	var tun relayclient.Status
	if mgr != nil {
		tun = mgr.Status()
	}
	res := map[string]any{
		"relayUrl":        rURL,
		"nodeId":          nodeID,
		"hasSecret":       rSec != "",
		"tunnelConnected": tun.Connected,
		"tunnelError":     tun.LastError,
		"online":          false,
		"nodes":           []any{},
	}
	if rURL == "" {
		writePlainJSON(w, http.StatusOK, res)
		return
	}
	c := &http.Client{Timeout: 5 * time.Second}
	t0 := time.Now()
	if resp, err := c.Get(rURL + "/_relay/health"); err == nil {
		var h map[string]any
		_ = json.NewDecoder(resp.Body).Decode(&h)
		resp.Body.Close()
		res["latencyMs"] = time.Since(t0).Milliseconds()
		res["online"] = resp.StatusCode == http.StatusOK
		if v, ok := h["version"].(string); ok {
			res["relayVersion"] = v
		}
		if u, ok := h["uptimeSec"]; ok {
			res["uptimeSec"] = u
		}
	}
	req, _ := http.NewRequest(http.MethodGet, rURL+"/_relay/nodes", nil)
	req.Header.Set("X-Relay-Secret", rSec)
	if resp, err := c.Do(req); err == nil {
		if resp.StatusCode == http.StatusOK {
			var nd struct {
				Nodes []map[string]any `json:"nodes"`
			}
			if json.NewDecoder(resp.Body).Decode(&nd) == nil && nd.Nodes != nil {
				res["nodes"] = nd.Nodes
			}
		}
		resp.Body.Close()
	}
	writePlainJSON(w, http.StatusOK, res)
}

func (s *Server) handleLocalRelayConfig(w http.ResponseWriter, r *http.Request) {
	var body struct {
		RelayURL string `json:"relayUrl"`
		Secret   string `json:"secret"`
		NodeID   string `json:"nodeId"`
	}
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
		writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid json"})
		return
	}
	newURL := strings.TrimRight(strings.TrimSpace(body.RelayURL), "/")
	newNode := strings.TrimSpace(body.NodeID)
	s.mu.Lock()
	newSec := strings.TrimSpace(body.Secret)
	if newSec == "" && newURL != "" {
		newSec = s.relaySecret
	}
	if newNode == "" {
		newNode = s.nodeID
	}
	s.relayURL, s.relaySecret, s.nodeID = newURL, newSec, newNode
	s.pairURI = ""
	if newURL == "" {
		s.pairMode = "lan"
	} else {
		s.pairMode = "relay"
	}
	mgr, cfgPath := s.relayMgr, s.launchCfgPath
	allowJoined := strings.Join(s.allowedDirs, ",")
	s.mu.Unlock()

	if cfgPath != "" {
		_ = os.MkdirAll(filepath.Dir(cfgPath), 0o700)
		cfg := map[string]string{"relay": newURL, "secret": newSec, "allowDir": allowJoined, "node": newNode}
		if raw, err := json.MarshalIndent(cfg, "", "  "); err == nil {
			_ = os.WriteFile(cfgPath, raw, 0o600)
		}
	}
	if mgr != nil {
		mgr.Apply(newURL, newSec, newNode)
	}
	writePlainJSON(w, http.StatusOK, map[string]any{"ok": true, "relayUrl": newURL, "nodeId": newNode})
}
