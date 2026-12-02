package server

import (
	"bytes"
	"encoding/json"
	"net/http"
	"os"
	"strings"
	"time"

	"github.com/chrisfang/antigravity-remote-bridge/internal/updater"
)

func (s *Server) SetRelayConfig(relayURL, relaySecret string) {
	s.mu.Lock()
	s.relayURL = strings.TrimRight(strings.TrimSpace(relayURL), "/")
	s.relaySecret = strings.TrimSpace(relaySecret)
	s.mu.Unlock()
}

func (s *Server) handleLocalUpdateCheck(w http.ResponseWriter) {
	info, err := updater.CheckLatest(s.version)
	if err != nil {
		writePlainJSON(w, http.StatusBadGateway, map[string]string{"error": err.Error()})
		return
	}
	s.mu.RLock()
	rURL := s.relayURL
	s.mu.RUnlock()

	relayVer := ""
	if rURL != "" {
		c := &http.Client{Timeout: 4 * time.Second}
		if resp, err := c.Get(rURL + "/_relay/health"); err == nil {
			var h struct{ Version string `json:"version"` }
			_ = json.NewDecoder(resp.Body).Decode(&h)
			resp.Body.Close()
			relayVer = h.Version
		}
	}
	writePlainJSON(w, http.StatusOK, map[string]any{
		"current":      info.Current,
		"latest":       info.Latest,
		"hasUpdate":    info.HasUpdate,
		"notes":        info.Notes,
		"relayEnabled": rURL != "",
		"relayVersion": relayVer,
	})
}

func (s *Server) handleLocalUpdateBridge(w http.ResponseWriter, r *http.Request) {
	var body struct{ GhProxy string `json:"ghProxy"` }
	_ = json.NewDecoder(r.Body).Decode(&body)

	tag, err := updater.SelfUpdate("agy-bridge", s.version, body.GhProxy)
	if err != nil {
		writePlainJSON(w, http.StatusBadGateway, map[string]string{"error": err.Error()})
		return
	}
	writePlainJSON(w, http.StatusOK, map[string]any{
		"ok":      true,
		"version": tag,
		"message": "Bridge 已强制覆盖更新至 " + tag + "，正在自动重启...",
	})
	if f, ok := w.(http.Flusher); ok {
		f.Flush()
	}
	go func() {
		time.Sleep(500 * time.Millisecond)
		_ = updater.SpawnReplacement()
		time.Sleep(300 * time.Millisecond)
		os.Exit(0)
	}()
}

func (s *Server) handleLocalUpdateRelay(w http.ResponseWriter, r *http.Request) {
	s.mu.RLock()
	rURL, rSec := s.relayURL, s.relaySecret
	s.mu.RUnlock()
	if rURL == "" {
		writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": "当前未配置云端 Relay"})
		return
	}
	var body struct{ GhProxy string `json:"ghProxy"` }
	_ = json.NewDecoder(r.Body).Decode(&body)
	payload, _ := json.Marshal(map[string]string{"ghProxy": body.GhProxy})

	req, _ := http.NewRequest(http.MethodPost, rURL+"/_relay/update", bytes.NewReader(payload))
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("X-Relay-Secret", rSec)

	c := &http.Client{Timeout: 90 * time.Second}
	resp, err := c.Do(req)
	if err != nil {
		writePlainJSON(w, http.StatusBadGateway, map[string]string{"error": "连接中继失败: " + err.Error()})
		return
	}
	defer resp.Body.Close()

	var out map[string]any
	_ = json.NewDecoder(resp.Body).Decode(&out)
	if resp.StatusCode != http.StatusOK {
		msg := "中继更新失败，请确认服务器上的 Relay 已升级至 v0.4.1+（旧版需先手动覆盖一次）"
		if e, ok := out["error"].(string); ok && e != "" {
			msg = e
		}
		writePlainJSON(w, http.StatusBadGateway, map[string]string{"error": msg})
		return
	}
	writePlainJSON(w, http.StatusOK, out)
}
