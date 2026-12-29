package server

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/e2ee"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/procutil"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
)

type terminalEvent struct {
	Type string `json:"type"` // cwd | status | stdout | stderr | exit | error
	Text string `json:"text,omitempty"`
	Cwd  string `json:"cwd,omitempty"`
	Code int    `json:"code,omitempty"`
}

func (s *Server) resolveTerminalDir(cwd string) (string, error) {
	return s.newProjectDir(cwd, control)
}

// parseStandaloneCD detects simple "cd <dir>" commands so the stateless exec
// API maintains an ergonomic working directory across consecutive commands.
func parseStandaloneCD(cmd string) (string, bool) {
	trimmed := strings.TrimSpace(cmd)
	if trimmed == "cd" {
		return "", true
	}
	if !strings.HasPrefix(strings.ToLower(trimmed), "cd ") {
		return "", false
	}
	rest := strings.TrimSpace(trimmed[3:])
	if strings.ContainsAny(rest, "&|;\n") {
		return "", false
	}
	rest = strings.Trim(rest, `"'`)
	return rest, true
}

func (s *Server) registerTermRun(runID string, cancel context.CancelFunc, dirs ...string) bool {
	if runID == "" {
		return false
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.termRuns == nil {
		s.termRuns = map[string]context.CancelFunc{}
	}
	if s.termRuns[runID] != nil {
		return false
	}
	if len(dirs) > 0 {
		if s.termDirs == nil {
			s.termDirs = map[string]string{}
		}
		s.termDirs[runID] = dirs[0]
	}
	s.termRuns[runID] = cancel
	return true
}

func (s *Server) unregisterTermRun(runID string) {
	if runID == "" {
		return
	}
	s.mu.Lock()
	delete(s.termRuns, runID)
	delete(s.termDirs, runID)
	s.mu.Unlock()
}

func (s *Server) cancelTermRun(runID string) bool {
	s.mu.Lock()
	cancel, ok := s.termRuns[runID]
	s.mu.Unlock()
	if ok && cancel != nil {
		cancel()
		return true
	}
	return false
}

func buildShellCommand(ctx context.Context, command, workdir string) *exec.Cmd {
	var cmd *exec.Cmd
	if runtime.GOOS == "windows" {
		wrapped := "[Console]::OutputEncoding = [System.Text.Encoding]::UTF8; " + command
		cmd = exec.CommandContext(ctx, "powershell", "-NoLogo", "-NoProfile", "-Command", wrapped)
	} else {
		cmd = exec.CommandContext(ctx, "/bin/sh", "-c", command)
	}
	cmd.Dir = workdir
	return procutil.PrepareProcessTree(cmd)
}

func (s *Server) handleTerminalCancel(w http.ResponseWriter, r *http.Request) {
	var body struct {
		RunID string `json:"runId"`
	}
	if err := readEncryptedJSON(r, &body); err != nil {
		writeEncryptedJSON(w, r, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}
	ok := s.cancelTermRun(strings.TrimSpace(body.RunID))
	writeEncryptedJSON(w, r, http.StatusOK, map[string]bool{"cancelled": ok})
}

func (s *Server) handleTerminalExec(w http.ResponseWriter, r *http.Request) {
	var body struct {
		RunID   string `json:"runId"`
		Command string `json:"command"`
		Cwd     string `json:"cwd"`
	}
	if err := readEncryptedJSON(r, &body); err != nil {
		writeEncryptedJSON(w, r, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}
	command := strings.TrimSpace(body.Command)
	if command == "" {
		writeEncryptedJSON(w, r, http.StatusBadRequest, map[string]string{"error": "command is required"})
		return
	}
	workdir, err := s.resolveTerminalDir(body.Cwd)
	if err != nil {
		writeEncryptedJSON(w, r, http.StatusForbidden, map[string]string{"error": err.Error()})
		return
	}

	w.Header().Set("Content-Type", "text/event-stream; charset=utf-8")
	w.Header().Set("Cache-Control", "no-cache")
	w.Header().Set("Connection", "keep-alive")
	w.Header().Set("X-Accel-Buffering", "no")

	key, aad := reqCrypto(r)
	flusher, _ := w.(http.Flusher)
	var (
		writeMu   sync.Mutex
		sseClosed bool
	)
	sseDone := make(chan struct{})
	defer func() {
		close(sseDone)
		writeMu.Lock()
		sseClosed = true
		writeMu.Unlock()
	}()
	sendEvt := func(evt terminalEvent) {
		writeMu.Lock()
		defer writeMu.Unlock()
		if sseClosed {
			return
		}
		plain, _ := json.Marshal(evt)
		env, err := e2ee.Encrypt(key, plain, aad)
		if err != nil {
			return
		}
		raw, _ := json.Marshal(env)
		_, _ = fmt.Fprintf(w, "data: %s\n\n", raw)
		if flusher != nil {
			flusher.Flush()
		}
	}
	w.WriteHeader(http.StatusOK)
	sendEvt(terminalEvent{Type: "cwd", Cwd: workdir})

	// Keep SSE alive across NAT/proxies during long commands or high-risk approval waits.
	go func() {
		ticker := time.NewTicker(15 * time.Second)
		defer ticker.Stop()
		for {
			select {
			case <-sseDone:
				return
			case <-r.Context().Done():
				return
			case <-ticker.C:
				writeMu.Lock()
				if !sseClosed {
					_, _ = fmt.Fprint(w, ": keepalive\n\n")
					if flusher != nil {
						flusher.Flush()
					}
				}
				writeMu.Unlock()
			}
		}
	}()

	if target, isCD := parseStandaloneCD(command); isCD {
		nextDir := workdir
		if target == "" {
			nextDir = workdir
		} else if filepath.IsAbs(target) {
			nextDir = target
		} else {
			nextDir = filepath.Join(workdir, target)
		}
		safeNext, cdErr := s.explicitDir(nextDir, control)
		if cdErr != nil {
			sendEvt(terminalEvent{Type: "stderr", Text: cdErr.Error() + "\n"})
			sendEvt(terminalEvent{Type: "exit", Code: 1, Cwd: workdir})
			return
		}
		sendEvt(terminalEvent{Type: "cwd", Cwd: safeNext})
		sendEvt(terminalEvent{Type: "exit", Code: 0, Cwd: safeNext})
		return
	}

	runCtx, cancel := context.WithTimeout(r.Context(), 10*time.Minute)
	defer cancel()
	runID := strings.TrimSpace(body.RunID)
	if runID == "" {
		runID = fmt.Sprintf("terminal_%d", queueSeq.Add(1))
	}
	if !s.registerTermRun(runID, cancel, workdir) {
		sendEvt(terminalEvent{Type: "error", Text: "终端任务正在运行"})
		return
	}
	defer s.unregisterTermRun(runID)

	if matched, level, reason := provider.EvaluateHighRisk(command); matched {
		sendEvt(terminalEvent{Type: "status", Text: "⚠️ 检测到高风险终端命令，等待审批：" + reason})
		approved, aprErr := s.requestProjectApproval(runCtx, workdir, provider.ApprovalPrompt{
			SessionID:  "",
			ProviderID: "terminal",
			Title:      "远程终端高危命令",
			Reason:     reason,
			Command:    command,
			RiskLevel:  level,
		})
		if aprErr != nil || !approved {
			msg := "已拒绝执行高风险命令"
			if aprErr != nil {
				msg = "审批未通过：" + aprErr.Error()
			}
			sendEvt(terminalEvent{Type: "error", Text: msg})
			sendEvt(terminalEvent{Type: "exit", Code: 130, Cwd: workdir})
			return
		}
		sendEvt(terminalEvent{Type: "status", Text: "✅ 审批已通过，开始执行..."})
	}

	if _, err := s.explicitDir(workdir, control); err != nil {
		sendEvt(terminalEvent{Type: "error", Text: err.Error()})
		return
	}
	cmd := buildShellCommand(runCtx, command, workdir)
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		sendEvt(terminalEvent{Type: "error", Text: err.Error()})
		return
	}
	stderr, err := cmd.StderrPipe()
	if err != nil {
		sendEvt(terminalEvent{Type: "error", Text: err.Error()})
		return
	}
	if err := cmd.Start(); err != nil {
		sendEvt(terminalEvent{Type: "error", Text: err.Error()})
		sendEvt(terminalEvent{Type: "exit", Code: 1, Cwd: workdir})
		return
	}

	var wg sync.WaitGroup
	pipe := func(rd io.Reader, kind string) {
		defer wg.Done()
		buf := make([]byte, 4096)
		for {
			n, rerr := rd.Read(buf)
			if n > 0 {
				sendEvt(terminalEvent{Type: kind, Text: string(buf[:n])})
			}
			if rerr != nil {
				return
			}
		}
	}
	wg.Add(2)
	go pipe(stdout, "stdout")
	go pipe(stderr, "stderr")
	wg.Wait()

	waitErr := cmd.Wait()
	code := 0
	if waitErr != nil {
		code = 1
		if errors.Is(runCtx.Err(), context.Canceled) {
			code = 130
			sendEvt(terminalEvent{Type: "status", Text: "^C 已中断"})
		} else if errors.Is(runCtx.Err(), context.DeadlineExceeded) {
			code = 124
			sendEvt(terminalEvent{Type: "status", Text: "⏱ 命令执行超时已终止"})
		} else {
			var exitErr *exec.ExitError
			if errors.As(waitErr, &exitErr) {
				code = exitErr.ExitCode()
			}
		}
	}
	sendEvt(terminalEvent{Type: "exit", Code: code, Cwd: workdir})
}
