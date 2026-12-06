package main

import (
	"io"
	"log"
	"os"
	"path/filepath"
	"runtime/debug"
)

const maxBridgeLogBytes = 2 * 1024 * 1024

// safeMultiWriter writes to every destination independently so an invalid
// os.Stderr handle in Windows GUI (-H windowsgui) builds never blocks file logs.
type safeMultiWriter struct {
	writers []io.Writer
}

func (m safeMultiWriter) Write(p []byte) (int, error) {
	for _, w := range m.writers {
		if w != nil {
			_, _ = w.Write(p)
		}
	}
	return len(p), nil
}

// setupBridgeLogging persists bridge logs and Go runtime crash dumps under
// ~/.meshdesk so GUI (-H windowsgui) exits never vanish without a trace.
func setupBridgeLogging(dataDir string) {
	if dataDir == "" {
		return
	}
	_ = os.MkdirAll(dataDir, 0o700)

	logPath := filepath.Join(dataDir, "bridge.log")
	if info, err := os.Stat(logPath); err == nil && info.Size() > maxBridgeLogBytes {
		_ = os.Rename(logPath, logPath+".old")
	}
	if lf, err := os.OpenFile(logPath, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o600); err == nil {
		log.SetFlags(log.LstdFlags | log.Lmicroseconds)
		log.SetOutput(safeMultiWriter{writers: []io.Writer{lf, os.Stderr}})
	}

	crashPath := filepath.Join(dataDir, "bridge_crash.log")
	if info, err := os.Stat(crashPath); err == nil && info.Size() > maxBridgeLogBytes {
		_ = os.Rename(crashPath, crashPath+".old")
	}
	if cf, err := os.OpenFile(crashPath, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o600); err == nil {
		_ = debug.SetCrashOutput(cf, debug.CrashOptions{})
	}
}
