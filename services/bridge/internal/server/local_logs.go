package server

import (
	"net/http"
	"sync"
	"time"
)

type diagLogEntry struct {
	At        time.Time `json:"at"`
	Action    string    `json:"action"`
	SessionID string    `json:"sessionId,omitempty"`
	Provider  string    `json:"provider,omitempty"`
	Model     string    `json:"model,omitempty"`
	Effort    string    `json:"effort,omitempty"`
	ElapsedMs int64     `json:"elapsedMs,omitempty"`
	OK        bool      `json:"ok"`
	Error     string    `json:"error,omitempty"`
}

var (
	diagMu   sync.Mutex
	diagLogs []diagLogEntry
)

func recordDiagLog(e diagLogEntry) {
	if e.At.IsZero() {
		e.At = time.Now()
	}
	diagMu.Lock()
	diagLogs = append(diagLogs, e)
	if len(diagLogs) > 80 {
		diagLogs = diagLogs[len(diagLogs)-80:]
	}
	diagMu.Unlock()
}

func (s *Server) handleLocalLogs(w http.ResponseWriter) {
	diagMu.Lock()
	out := append([]diagLogEntry(nil), diagLogs...)
	diagMu.Unlock()
	writePlainJSON(w, http.StatusOK, map[string]any{"logs": out})
}
