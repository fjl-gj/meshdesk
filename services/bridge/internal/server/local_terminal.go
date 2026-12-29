package server

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

func (s *Server) handleLocalTerminalExec(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Command string `json:"command"`
		Cwd     string `json:"cwd"`
		RunID   string `json:"runId"`
	}
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil || strings.TrimSpace(body.Command) == "" {
		writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": "command is required"})
		return
	}
	dir, err := s.resolveTerminalDir(body.Cwd)
	if err != nil {
		writePlainJSON(w, http.StatusForbidden, map[string]string{"error": err.Error()})
		return
	}
	flusher, _ := w.(http.Flusher)
	w.Header().Set("Content-Type", "text/event-stream; charset=utf-8")
	w.Header().Set("Cache-Control", "no-cache")
	w.Header().Set("X-Accel-Buffering", "no")
	w.WriteHeader(http.StatusOK)

	var mu sync.Mutex
	send := func(ev terminalEvent) {
		raw, _ := json.Marshal(ev)
		mu.Lock()
		_, _ = fmt.Fprintf(w, "data: %s\n\n", raw)
		if flusher != nil {
			flusher.Flush()
		}
		mu.Unlock()
	}

	if target, isCD := parseStandaloneCD(body.Command); isCD {
		nextDir := target
		if nextDir == "" {
			nextDir = dir
		} else if !filepath.IsAbs(nextDir) {
			nextDir = filepath.Join(dir, nextDir)
		}
		safeNext, verr := s.resolveTerminalDir(nextDir)
		if verr != nil {
			send(terminalEvent{Type: "error", Text: verr.Error()})
			send(terminalEvent{Type: "exit", Code: 1})
			return
		}
		send(terminalEvent{Type: "cwd", Cwd: safeNext})
		send(terminalEvent{Type: "exit", Code: 0})
		return
	}

	ctx, cancel := context.WithTimeout(r.Context(), 5*time.Minute)
	defer cancel()
	runID := strings.TrimSpace(body.RunID)
	if runID == "" {
		runID = fmt.Sprintf("terminal_%d", queueSeq.Add(1))
	}
	if !s.registerTermRun(runID, cancel, dir) {
		send(terminalEvent{Type: "error", Text: "终端任务正在运行"})
		return
	}
	defer s.unregisterTermRun(runID)

	send(terminalEvent{Type: "cwd", Cwd: dir})
	if _, err := s.explicitDir(dir, control); err != nil {
		send(terminalEvent{Type: "error", Text: err.Error()})
		return
	}
	cmd := buildShellCommand(ctx, body.Command, dir)
	stdout, _ := cmd.StdoutPipe()
	stderr, _ := cmd.StderrPipe()
	if err := cmd.Start(); err != nil {
		send(terminalEvent{Type: "error", Text: err.Error()})
		send(terminalEvent{Type: "exit", Code: 1})
		return
	}
	var wg sync.WaitGroup
	pump := func(rd io.Reader, kind string) {
		defer wg.Done()
		buf := make([]byte, 4096)
		for {
			n, rerr := rd.Read(buf)
			if n > 0 {
				send(terminalEvent{Type: kind, Text: string(buf[:n])})
			}
			if rerr != nil {
				return
			}
		}
	}
	wg.Add(2)
	go pump(stdout, "stdout")
	go pump(stderr, "stderr")
	wg.Wait()
	exitCode := 0
	if werr := cmd.Wait(); werr != nil {
		exitCode = 1
	}
	send(terminalEvent{Type: "exit", Code: exitCode})
}

func (s *Server) handleLocalTerminalCancel(w http.ResponseWriter, r *http.Request) {
	var body struct {
		RunID string `json:"runId"`
	}
	_ = json.NewDecoder(r.Body).Decode(&body)
	writePlainJSON(w, http.StatusOK, map[string]bool{"cancelled": s.cancelTermRun(strings.TrimSpace(body.RunID))})
}
