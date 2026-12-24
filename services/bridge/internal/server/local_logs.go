package server

import (
	"net/http"
	"runtime"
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

type DiagnosticsSnapshot struct {
	DeviceName       string         `json:"deviceName"`
	Version          string         `json:"version"`
	GOOS             string         `json:"goos"`
	GOARCH           string         `json:"goarch"`
	UptimeSec        int64          `json:"uptimeSec"`
	PairMode         string         `json:"pairMode,omitempty"`
	RelayURL         string         `json:"relayUrl,omitempty"`
	ActiveRuns       int            `json:"activeRuns"`
	QueuedTurns      int            `json:"queuedTurns"`
	PendingApprovals int            `json:"pendingApprovals"`
	AllowedDirs      []string       `json:"allowedDirs"`
	Logs             []diagLogEntry `json:"logs"`
}

var (
	bridgeStartedAt = time.Now()
	diagMu          sync.Mutex
	diagLogs        []diagLogEntry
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

func snapshotDiagLogs() []diagLogEntry {
	diagMu.Lock()
	out := append([]diagLogEntry(nil), diagLogs...)
	diagMu.Unlock()
	if out == nil {
		out = []diagLogEntry{}
	}
	return out
}

func (s *Server) collectDiagnostics() DiagnosticsSnapshot {
	s.mu.RLock()
	pm, rURL := s.pairMode, s.relayURL
	uniqRuns := make(map[*detachedRun]struct{}, len(s.runs))
	for _, r := range s.runs {
		if r != nil {
			uniqRuns[r] = struct{}{}
		}
	}
	qTotal := 0
	for _, q := range s.queues {
		qTotal += len(q)
	}
	s.mu.RUnlock()
	return DiagnosticsSnapshot{
		DeviceName:       s.deviceName,
		Version:          s.version,
		GOOS:             runtime.GOOS,
		GOARCH:           runtime.GOARCH,
		UptimeSec:        int64(time.Since(bridgeStartedAt).Seconds()),
		PairMode:         pm,
		RelayURL:         rURL,
		ActiveRuns:       len(uniqRuns),
		QueuedTurns:      qTotal,
		PendingApprovals: len(s.listPendingApprovals()),
		AllowedDirs:      s.visibleDirs(view),
		Logs:             snapshotDiagLogs(),
	}
}

func (s *Server) handleLocalLogs(w http.ResponseWriter) {
	writePlainJSON(w, http.StatusOK, map[string]any{"logs": snapshotDiagLogs()})
}

func (s *Server) handleDiagnosticsE2EE(w http.ResponseWriter, r *http.Request) {
	writeEncryptedJSON(w, r, http.StatusOK, s.collectDiagnostics())
}
