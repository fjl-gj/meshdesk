package discovery

import (
	"os"
	"path/filepath"
	"testing"
)

func TestParseClaudeSessionExtractsThoughtAndToolSteps(t *testing.T) {
	dir := t.TempDir()
	p := filepath.Join(dir, "s1.jsonl")
	content := `{"type":"user","cwd":"/repo","timestamp":"2026-12-04T10:00:00Z","message":{"content":"fix bug"}}
{"type":"assistant","timestamp":"2026-12-04T10:00:02Z","message":{"model":"claude-sonnet","content":[{"type":"thinking","thinking":"Inspect main.go first"},{"type":"tool_use","name":"Read","input":{"file_path":"main.go"}}]}}
{"type":"assistant","timestamp":"2026-12-04T10:00:05Z","message":{"model":"claude-sonnet","content":[{"type":"text","text":"Fixed the nil guard."}]}}
`
	if err := os.WriteFile(p, []byte(content), 0o600); err != nil {
		t.Fatal(err)
	}
	_, _, _, msgs := parseClaudeSession(p)
	if len(msgs) != 2 {
		t.Fatalf("expected 2 messages, got %d", len(msgs))
	}
	a := msgs[1]
	if a.Thought != "Inspect main.go first" {
		t.Fatalf("unexpected thought: %q", a.Thought)
	}
	if len(a.ToolSteps) != 1 || a.ToolSteps[0].ToolName != "Read" || a.ToolSteps[0].Summary != "main.go" {
		t.Fatalf("unexpected toolSteps: %+v", a.ToolSteps)
	}
}

func TestParseCodexSessionExtractsReasoningAndFunctionCalls(t *testing.T) {
	dir := t.TempDir()
	p := filepath.Join(dir, "rollout-1.jsonl")
	content := `{"type":"session_meta","payload":{"id":"t1","cwd":"/repo"}}
{"type":"response_item","timestamp":"2026-12-04T10:00:00Z","payload":{"type":"message","role":"user","content":[{"text":"run tests"}]}}
{"type":"response_item","timestamp":"2026-12-04T10:00:01Z","payload":{"type":"reasoning","summary":[{"text":"Check go test suite"}]}}
{"type":"response_item","timestamp":"2026-12-04T10:00:02Z","payload":{"type":"function_call","name":"exec_command","arguments":"{\"cmd\":\"go test ./...\"}"}}
{"type":"response_item","timestamp":"2026-12-04T10:00:04Z","payload":{"type":"message","role":"assistant","content":[{"text":"All tests pass."}]}}
`
	if err := os.WriteFile(p, []byte(content), 0o600); err != nil {
		t.Fatal(err)
	}
	_, _, _, msgs := parseCodexSession(p)
	if len(msgs) != 2 {
		t.Fatalf("expected 2 messages, got %d", len(msgs))
	}
	a := msgs[1]
	if a.Thought != "Check go test suite" {
		t.Fatalf("unexpected thought: %q", a.Thought)
	}
	if len(a.ToolSteps) != 1 || a.ToolSteps[0].ToolName != "exec_command" || a.ToolSteps[0].Summary != "go test ./..." {
		t.Fatalf("unexpected toolSteps: %+v", a.ToolSteps)
	}
}
