package discovery

import (
	"os"
	"path/filepath"
	"testing"
)

func TestAntigravityTranscriptIncrementalSeekAndTruncate(t *testing.T) {
	tr := filepath.Join(t.TempDir(), "transcript.jsonl")
	line1 := `{"type":"USER_INPUT","content":"<USER_REQUEST>first prompt</USER_REQUEST>","created_at":"2026-12-06T01:00:00Z"}` + "\n"
	line2 := `{"type":"PLANNER_RESPONSE","content":"first reply","model":"gemini-4-neon","created_at":"2026-12-06T01:00:02Z"}` + "\n"
	if err := os.WriteFile(tr, []byte(line1+line2), 0o600); err != nil {
		t.Fatal(err)
	}

	info1, _ := os.Stat(tr)
	msgs1, title1, model1 := parseAntigravityTranscriptCached(tr, info1.ModTime(), info1.Size())
	if len(msgs1) != 2 || title1 != "first prompt" || model1 != "gemini-4-neon" {
		t.Fatalf("unexpected initial parse: len=%d title=%q model=%q", len(msgs1), title1, model1)
	}

	// Append a new turn incrementally.
	line3 := `{"type":"USER_INPUT","content":"<USER_REQUEST>second prompt</USER_REQUEST>","created_at":"2026-12-06T01:01:00Z"}` + "\n"
	line4 := `{"type":"PLANNER_RESPONSE","content":"second reply","model":"gemini-4-carbon","created_at":"2026-12-06T01:01:03Z"}` + "\n"
	f, err := os.OpenFile(tr, os.O_WRONLY|os.O_APPEND, 0o600)
	if err != nil {
		t.Fatal(err)
	}
	_, _ = f.WriteString(line3 + line4)
	_ = f.Close()

	info2, _ := os.Stat(tr)
	msgs2, title2, model2 := parseAntigravityTranscriptCached(tr, info2.ModTime(), info2.Size())
	if len(msgs2) != 4 || msgs2[2].ID != "u_3" || msgs2[3].ID != "a_4" || title2 != "first prompt" || model2 != "gemini-4-carbon" {
		t.Fatalf("unexpected incremental parse: len=%d ids=%v title=%q model=%q", len(msgs2), []string{msgs2[2].ID, msgs2[3].ID}, title2, model2)
	}

	// Truncate/rewrite smaller file and ensure fallback to full re-read.
	shortLine := `{"type":"USER_INPUT","content":"<USER_REQUEST>reset</USER_REQUEST>","created_at":"2026-12-06T01:02:00Z"}` + "\n"
	if err := os.WriteFile(tr, []byte(shortLine), 0o600); err != nil {
		t.Fatal(err)
	}
	info3, _ := os.Stat(tr)
	msgs3, title3, _ := parseAntigravityTranscriptCached(tr, info3.ModTime(), info3.Size())
	if len(msgs3) != 1 || title3 != "reset" || msgs3[0].ID != "u_1" {
		t.Fatalf("unexpected truncated parse: len=%d title=%q", len(msgs3), title3)
	}
}
