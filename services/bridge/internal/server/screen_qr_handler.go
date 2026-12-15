package server

import (
	"encoding/base64"
	"net/http"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/screenqr"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/weixinbot"
)

func (s *Server) handleScreenQRScanE2EE(w http.ResponseWriter, r *http.Request) {
	s.mu.RLock()
	scanner := s.screenQRScanner
	s.mu.RUnlock()
	if scanner == nil {
		scanner = screenqr.CaptureAndScan
	}
	res, err := scanner()
	if err != nil {
		writeEncryptedJSON(w, r, http.StatusInternalServerError, map[string]string{"error": err.Error()})
		return
	}
	writeEncryptedJSON(w, r, http.StatusOK, res)
}

type weixinRemoteResp struct {
	weixinbot.StatusSnapshot
	QRPNGBase64 string `json:"qrPngBase64,omitempty"`
}

func (s *Server) buildWeixinRemoteResp(st weixinbot.StatusSnapshot) weixinRemoteResp {
	out := weixinRemoteResp{StatusSnapshot: st}
	if png, ok := s.weixinBot().QRPNG(); ok && len(png) > 0 {
		out.QRPNGBase64 = base64.StdEncoding.EncodeToString(png)
	}
	return out
}

func (s *Server) handleWeixinStatusE2EE(w http.ResponseWriter, r *http.Request) {
	st := s.weixinBot().Status()
	writeEncryptedJSON(w, r, http.StatusOK, s.buildWeixinRemoteResp(st))
}

func (s *Server) handleWeixinStartQRE2EE(w http.ResponseWriter, r *http.Request) {
	st, err := s.weixinBot().StartQRLogin()
	if err != nil {
		writeEncryptedJSON(w, r, http.StatusBadGateway, map[string]any{
			"error":  err.Error(),
			"status": st,
		})
		return
	}
	writeEncryptedJSON(w, r, http.StatusOK, s.buildWeixinRemoteResp(st))
}

func (s *Server) handleWeixinDisconnectE2EE(w http.ResponseWriter, r *http.Request) {
	if err := s.weixinBot().Disconnect(); err != nil {
		writeEncryptedJSON(w, r, http.StatusInternalServerError, map[string]string{"error": err.Error()})
		return
	}
	writeEncryptedJSON(w, r, http.StatusOK, s.buildWeixinRemoteResp(s.weixinBot().Status()))
}
