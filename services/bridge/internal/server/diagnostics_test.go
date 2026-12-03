package server

import "testing"

func TestCollectDiagnosticsCountsAndLogs(t *testing.T) {
	s := &Server{
		deviceName:  "TestHost",
		version:     "0.10.30",
		allowedDirs: []string{"/workspace"},
	}
	run := newDetachedRun("s1", "r1", "hello", func() {})
	s.registerRun(run)
	defer s.unregisterRun(run)
	s.enqueueTurn("s1", QueuedTurn{Prompt: "queued"})
	recordDiagLog(diagLogEntry{
		Action:    "send_message",
		SessionID: "s1",
		Provider:  "codex",
		ElapsedMs: 1200,
		OK:        true,
	})

	snap := s.collectDiagnostics()
	if snap.DeviceName != "TestHost" || snap.Version != "0.10.30" {
		t.Fatalf("unexpected header: %+v", snap)
	}
	if snap.ActiveRuns != 1 || snap.QueuedTurns != 1 {
		t.Fatalf("expected 1 active run and 1 queued turn, got %+v", snap)
	}
	if len(snap.Logs) == 0 {
		t.Fatal("expected recorded diag logs in snapshot")
	}
}
