package server

import (
	"encoding/json"
	"fmt"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/keepawake"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/relayclient"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/store"
)

func (s *Server) SetRelayManager(mgr *relayclient.Manager, rStore *store.RelayStore, nodeID, cfgPath string) {
	s.mu.Lock()
	s.relayMgr = mgr
	s.relayStore = rStore
	s.nodeID = strings.TrimSpace(nodeID)
	s.launchCfgPath = cfgPath
	s.mu.Unlock()
}

func (s *Server) applyRelayTarget(newURL, newSec, newNode string) {
	newURL = strings.TrimRight(strings.TrimSpace(newURL), "/")
	newSec = strings.TrimSpace(newSec)
	newNode = strings.TrimSpace(newNode)
	s.mu.Lock()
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
		cfg := map[string]any{}
		if prev, err := os.ReadFile(cfgPath); err == nil {
			_ = json.Unmarshal(prev, &cfg)
		}
		cfg["relay"] = newURL
		cfg["secret"] = newSec
		cfg["allowDir"] = allowJoined
		cfg["node"] = newNode
		if raw, err := json.MarshalIndent(cfg, "", "  "); err == nil {
			_ = os.WriteFile(cfgPath, raw, 0o600)
		}
	}
	if mgr != nil {
		mgr.Apply(newURL, newSec, newNode)
	}
}

func (s *Server) ApplySavedKeepAwake() {
	s.mu.RLock()
	cfgPath := s.launchCfgPath
	s.mu.RUnlock()
	want := true
	if cfgPath != "" {
		if prev, err := os.ReadFile(cfgPath); err == nil {
			cfg := map[string]any{}
			if json.Unmarshal(prev, &cfg) == nil {
				if v, ok := cfg["keepAwake"].(bool); ok {
					want = v
				}
			}
		}
	}
	keepawake.SetEnabled(want)
}

func (s *Server) handleLocalKeepAwake(w http.ResponseWriter, r *http.Request) {
	if r.Method == http.MethodGet {
		writePlainJSON(w, http.StatusOK, map[string]any{
			"enabled":   keepawake.Enabled(),
			"supported": keepawake.Supported(),
		})
		return
	}
	var body struct {
		Enabled bool `json:"enabled"`
	}
	if json.NewDecoder(r.Body).Decode(&body) != nil {
		writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid payload"})
		return
	}
	actual := keepawake.SetEnabled(body.Enabled)
	s.mu.RLock()
	cfgPath := s.launchCfgPath
	s.mu.RUnlock()
	if cfgPath != "" {
		_ = os.MkdirAll(filepath.Dir(cfgPath), 0o700)
		cfg := map[string]any{}
		if prev, err := os.ReadFile(cfgPath); err == nil {
			_ = json.Unmarshal(prev, &cfg)
		}
		cfg["keepAwake"] = actual
		if raw, err := json.MarshalIndent(cfg, "", "  "); err == nil {
			_ = os.WriteFile(cfgPath, raw, 0o600)
		}
	}
	writePlainJSON(w, http.StatusOK, map[string]any{
		"ok":        true,
		"enabled":   actual,
		"supported": keepawake.Supported(),
	})
}

func (s *Server) savePreferredListenPort(port int) error {
	s.mu.RLock()
	cfgPath := s.launchCfgPath
	s.mu.RUnlock()
	if cfgPath == "" {
		return nil
	}
	_ = os.MkdirAll(filepath.Dir(cfgPath), 0o700)
	cfg := map[string]any{}
	if prev, err := os.ReadFile(cfgPath); err == nil {
		_ = json.Unmarshal(prev, &cfg)
	}
	cfg["listenPort"] = port
	raw, err := json.MarshalIndent(cfg, "", "  ")
	if err != nil {
		return err
	}
	return os.WriteFile(cfgPath, raw, 0o600)
}

func probeRelayEndpoint(rawURL, secret string) map[string]any {
	u := strings.TrimRight(strings.TrimSpace(rawURL), "/")
	if u == "" && strings.HasPrefix(strings.TrimSpace(secret), "mdk1.") {
		u = "https://relay.meshdeskai.com"
	}
	if u == "" {
		return map[string]any{"ok": false, "code": "empty_url", "diagnosis": "中继地址不能为空"}
	}
	parsed, err := url.Parse(u)
	if err != nil || parsed.Host == "" || (parsed.Scheme != "http" && parsed.Scheme != "https") {
		return map[string]any{"ok": false, "code": "invalid_url", "diagnosis": "地址格式错误，需以 http:// 或 https:// 开头"}
	}
	c := &http.Client{Timeout: 5 * time.Second}
	t0 := time.Now()
	resp, err := c.Get(u + "/_relay/health")
	if err != nil {
		return map[string]any{"ok": false, "code": "unreachable", "diagnosis": "无法连接中继（请检查 IP、端口与云服务器防火墙）"}
	}
	latency := time.Since(t0).Milliseconds()
	var h map[string]any
	_ = json.NewDecoder(resp.Body).Decode(&h)
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK || h["zeroKnowledge"] != true {
		return map[string]any{"ok": false, "code": "not_relay", "latencyMs": latency, "diagnosis": "目标端口不是 MeshDesk Relay 服务"}
	}
	ver, _ := h["version"].(string)
	remoteUpdateEnabled := true
	if v, ok := h["remoteUpdateEnabled"].(bool); ok {
		remoteUpdateEnabled = v
	}
	out := map[string]any{
		"ok":                  true,
		"code":                "ok",
		"latencyMs":           latency,
		"version":             ver,
		"remoteUpdateEnabled": remoteUpdateEnabled,
		"nodes":               []any{},
	}
	sec := strings.TrimSpace(secret)
	if sec == "" {
		out["code"] = "no_secret"
		out["diagnosis"] = "服务在线（未填口令，无法校验 Secret 与查询节点）"
		return out
	}
	if strings.HasPrefix(sec, "mdk1.") {
		vReq, _ := http.NewRequest(http.MethodGet, u+"/_relay/token/verify", nil)
		vReq.Header.Set("X-Relay-Secret", sec)
		if vResp, vErr := c.Do(vReq); vErr == nil {
			var vj map[string]any
			_ = json.NewDecoder(vResp.Body).Decode(&vj)
			vResp.Body.Close()
			if vResp.StatusCode == http.StatusOK && vj["valid"] == true {
				plan, _ := vj["plan"].(string)
				maxN, _ := vj["maxNodes"].(float64)
				expSec, _ := vj["exp"].(float64)
				expStr := ""
				if expSec > 0 {
					expStr = " · 到期 " + time.Unix(int64(expSec), 0).Format("2006-01-02")
				}
				out["mode"] = "cloud"
				out["plan"] = plan
				out["exp"] = int64(expSec)
				out["maxNodes"] = int(maxN)
				out["diagnosis"] = fmt.Sprintf("官方云中继已验证 · %s 套餐（上限 %d 台%s）", strings.ToUpper(plan), int(maxN), expStr)
				return out
			}
			code, _ := vj["code"].(string)
			msg, _ := vj["error"].(string)
			if code == "" {
				code = "bad_secret"
			}
			if msg == "" {
				msg = "官方中继凭证校验失败"
			}
			out["ok"] = false
			out["code"] = code
			out["diagnosis"] = msg
			return out
		}
	}
	req, _ := http.NewRequest(http.MethodGet, u+"/_relay/nodes", nil)
	req.Header.Set("X-Relay-Secret", sec)
	nResp, err := c.Do(req)
	if err != nil {
		out["diagnosis"] = "健康检查通过，但节点探测超时"
		return out
	}
	defer nResp.Body.Close()
	if nResp.StatusCode == http.StatusForbidden {
		out["ok"] = false
		out["code"] = "bad_secret"
		out["diagnosis"] = "口令（Secret）错误，服务器拒绝鉴权 (HTTP 403)"
		return out
	}
	if nResp.StatusCode == http.StatusNotFound {
		out["code"] = "legacy_relay"
		out["diagnosis"] = "中继在线但版本偏旧（建议更新至 v0.7.0+ 支持节点与状态查询）"
		return out
	}
	var nd struct {
		Nodes []map[string]any `json:"nodes"`
	}
	if json.NewDecoder(nResp.Body).Decode(&nd) == nil && nd.Nodes != nil {
		out["nodes"] = nd.Nodes
	}
	out["diagnosis"] = "连接正常，口令校验通过"
	return out
}

func (s *Server) handleLocalRelaysList(w http.ResponseWriter) {
	s.mu.RLock()
	rStore, mgr := s.relayStore, s.relayMgr
	s.mu.RUnlock()
	var tun relayclient.Status
	if mgr != nil {
		tun = mgr.Status()
	}
	if rStore == nil {
		writePlainJSON(w, http.StatusOK, map[string]any{"activeId": "", "tunnel": tun, "items": []any{}})
		return
	}
	activeID, items := rStore.List()
	sanitized := make([]map[string]any, 0, len(items))
	for _, it := range items {
		sanitized = append(sanitized, map[string]any{
			"id":         it.ID,
			"name":       it.Name,
			"url":        it.URL,
			"nodeId":     it.NodeID,
			"hasSecret":  it.Secret != "",
			"ghProxy":    it.GhProxy,
			"sshHost":    it.SSHHost,
			"sshPort":    it.SSHPort,
			"sshUser":    it.SSHUser,
			"sshKeyPath": it.SSHKeyPath,
		})
	}
	writePlainJSON(w, http.StatusOK, map[string]any{
		"activeId": activeID,
		"tunnel":   tun,
		"items":    sanitized,
	})
}

func (s *Server) handleLocalRelaysUpsert(w http.ResponseWriter, r *http.Request) {
	if s.relayStore == nil {
		writePlainJSON(w, http.StatusInternalServerError, map[string]string{"error": "relay store unavailable"})
		return
	}
	var in store.RelayProfile
	if err := json.NewDecoder(r.Body).Decode(&in); err != nil {
		writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid json"})
		return
	}
	if strings.TrimSpace(in.URL) == "" && strings.HasPrefix(strings.TrimSpace(in.Secret), "mdk1.") {
		in.URL = "https://relay.meshdeskai.com"
		if strings.TrimSpace(in.Name) == "" {
			in.Name = "MeshDesk Cloud"
		}
	}
	if strings.TrimSpace(in.URL) == "" {
		writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": "中继地址不能为空"})
		return
	}
	saved, err := s.relayStore.Upsert(in)
	if err != nil {
		writePlainJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
		return
	}
	if active, ok := s.relayStore.Active(); ok && active.ID == saved.ID {
		s.applyRelayTarget(saved.URL, saved.Secret, saved.NodeID)
	}
	writePlainJSON(w, http.StatusOK, map[string]any{"ok": true, "id": saved.ID})
}

func (s *Server) handleLocalRelaysDelete(w http.ResponseWriter, r *http.Request) {
	var body struct{ ID string `json:"id"` }
	_ = json.NewDecoder(r.Body).Decode(&body)
	wasActive, err := s.relayStore.Delete(strings.TrimSpace(body.ID))
	if err != nil {
		writePlainJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
		return
	}
	if wasActive {
		s.applyRelayTarget("", "", "")
	}
	writePlainJSON(w, http.StatusOK, map[string]any{"ok": true})
}

func (s *Server) handleLocalRelaysActivate(w http.ResponseWriter, r *http.Request) {
	var body struct{ ID string `json:"id"` }
	_ = json.NewDecoder(r.Body).Decode(&body)
	prof, ok, err := s.relayStore.SetActive(strings.TrimSpace(body.ID))
	if err != nil {
		writePlainJSON(w, http.StatusNotFound, map[string]string{"error": "未找到该中继配置"})
		return
	}
	if !ok {
		s.applyRelayTarget("", "", "")
	} else {
		s.applyRelayTarget(prof.URL, prof.Secret, prof.NodeID)
	}
	writePlainJSON(w, http.StatusOK, map[string]any{"ok": true, "activeId": prof.ID})
}

func (s *Server) handleLocalRelaysProbe(w http.ResponseWriter, r *http.Request) {
	var body struct {
		ID     string `json:"id"`
		URL    string `json:"url"`
		Secret string `json:"secret"`
	}
	_ = json.NewDecoder(r.Body).Decode(&body)
	targetURL := strings.TrimSpace(body.URL)
	targetSec := strings.TrimSpace(body.Secret)
	if body.ID != "" && s.relayStore != nil {
		if prof, ok := s.relayStore.Get(body.ID); ok {
			if targetURL == "" {
				targetURL = prof.URL
			}
			if targetSec == "" {
				targetSec = prof.Secret
			}
		}
	}
	writePlainJSON(w, http.StatusOK, probeRelayEndpoint(targetURL, targetSec))
}

func (s *Server) handleListRelaysE2EE(w http.ResponseWriter, r *http.Request) {
	s.mu.RLock()
	rStore := s.relayStore
	s.mu.RUnlock()
	if rStore == nil {
		writeEncryptedJSON(w, r, http.StatusOK, map[string]any{"activeId": "", "items": []any{}})
		return
	}
	activeID, items := rStore.List()
	writeEncryptedJSON(w, r, http.StatusOK, map[string]any{
		"activeId": activeID,
		"items":    items,
	})
}
