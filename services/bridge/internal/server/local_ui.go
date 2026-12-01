package server

import (
	_ "embed"
	"encoding/json"
	"net"
	"net/http"
	"path/filepath"
	"strings"
	"time"

	qrcode "github.com/skip2/go-qrcode"
)

//go:embed ui.html
var embeddedUIHTML []byte

func isLoopbackLocal(r *http.Request) bool {
	if r.Host == "bridge.local" || r.Header.Get("X-Forwarded-For") != "" {
		return false
	}
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		host = r.RemoteAddr
	}
	ip := net.ParseIP(host)
	return ip != nil && ip.IsLoopback()
}

func (s *Server) SetPairURIBuilder(fn func() (string, time.Time)) {
	s.pairBuilder = fn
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
	switch {
	case p == "/ui" && r.Method == http.MethodGet:
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		_, _ = w.Write(embeddedUIHTML)
	case p == "/local/state" && r.Method == http.MethodGet:
		s.handleLocalState(w)
	case p == "/local/pair/refresh" && r.Method == http.MethodPost:
		uri, exp := s.refreshPairURI()
		writePlainJSON(w, http.StatusOK, map[string]any{"pairUri": uri, "expiresAt": exp.Format("15:04:05")})
	case p == "/local/qr.png" && r.Method == http.MethodGet:
		uri := s.currentPairURI()
		png, err := qrcode.Encode(uri, qrcode.Medium, 280)
		if err != nil {
			http.Error(w, "qr error", http.StatusInternalServerError)
			return true
		}
		w.Header().Set("Content-Type", "image/png")
		w.Header().Set("Cache-Control", "no-store")
		_, _ = w.Write(png)
	case p == "/local/devices/revoke" && r.Method == http.MethodPost:
		var body struct{ DeviceID string `json:"deviceId"` }
		if json.NewDecoder(r.Body).Decode(&body) == nil && body.DeviceID != "" {
			s.auth.Revoke(body.DeviceID)
		}
		writePlainJSON(w, http.StatusOK, map[string]bool{"ok": true})
	case p == "/local/allow-dirs" && r.Method == http.MethodPost:
		var body struct{ Dir string `json:"dir"` }
		if json.NewDecoder(r.Body).Decode(&body) == nil && strings.TrimSpace(body.Dir) != "" {
			if abs, err := filepath.Abs(strings.TrimSpace(body.Dir)); err == nil {
				s.addAllowedDir(abs)
			}
		}
		writePlainJSON(w, http.StatusOK, map[string]any{"allowedDirs": s.getAllowedDirs()})
	default:
		http.NotFound(w, r)
	}
	return true
}

func (s *Server) handleLocalState(w http.ResponseWriter) {
	uri := s.currentPairURI()
	exp := s.pairExp.Format("15:04:05")
	writePlainJSON(w, http.StatusOK, map[string]any{
		"deviceName":  s.deviceName,
		"version":     s.version,
		"providers":   s.registry.ListInfo(),
		"allowedDirs": s.getAllowedDirs(),
		"devices":     s.auth.ListDevices(),
		"pairUri":     uri,
		"expiresAt":   exp,
	})
}
