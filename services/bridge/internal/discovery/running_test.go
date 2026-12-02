package discovery

import (
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestCodexRunningDetection(t *testing.T) {
	dir := t.TempDir()
	activeFile := filepath.Join(dir, "active.jsonl")
	_ = os.WriteFile(activeFile, []byte(`{"type":"session_meta","payload":{"id":"s1","cwd":"E:/apps/demo"}}`+"\n"+`{"type":"event_msg","payload":{"type":"agent_reasoning"}}`+"\n"), 0o600)
	if !isCodexFileRunning(activeFile, time.Now()) {
		t.Fatal("expected active codex file to be running")
	}

	doneFile := filepath.Join(dir, "done.jsonl")
	_ = os.WriteFile(doneFile, []byte(`{"type":"session_meta","payload":{"id":"s2","cwd":"E:/apps/demo"}}`+"\n"+`{"type":"event_msg","payload":{"type":"task_complete"}}`+"\n"), 0o600)
	if isCodexFileRunning(doneFile, time.Now()) {
		t.Fatal("expected completed codex file not to be running")
	}
}

func TestClaudeIndexDiscovery(t *testing.T) {
	dir := t.TempDir()
	projDir := filepath.Join(dir, "demo-proj")
	_ = os.MkdirAll(projDir, 0o700)
	jsonl := `{"type":"user","sessionId":"c-100","cwd":"E:/apps/demo","timestamp":"2026-12-02T10:00:00Z","message":{"content":"帮我优化会话检测"}}` + "\n" +
		`{"type":"assistant","sessionId":"c-100","cwd":"E:/apps/demo","timestamp":"2026-12-02T10:00:05Z","message":{"model":"claude-sonnet-4","content":[{"type":"text","text":"好的，开始分析"}]}}` + "\n"
	_ = os.WriteFile(filepath.Join(projDir, "c-100.jsonl"), []byte(jsonl), 0o600)

	idx := NewClaudeIndex(dir)
	list := idx.List(10)
	if len(list) != 1 || list[0].ID != "cld_c-100" || list[0].Model != "claude-sonnet-4" {
		t.Fatalf("unexpected claude list: %+v", list)
	}
	det, err := idx.Load("c-100")
	if err != nil || len(det.Messages) != 2 {
		t.Fatalf("unexpected claude detail: err=%v msgs=%d", err, len(det.Messages))
	}
}

func TestCodexSubagentFiltered(t *testing.T) {
	dir := t.TempDir()
	sub := filepath.Join(dir, "sub.jsonl")
	_ = os.WriteFile(sub, []byte(`{"type":"session_meta","payload":{"id":"sub1","cwd":"E:/apps/demo","source":{"subagent":{"thread_spawn":{"depth":1}}},"agent_nickname":"Zeno"}}`+"\n"+`{"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"内部子任务"}]}}`+"\n"), 0o600)
	real := filepath.Join(dir, "real.jsonl")
	_ = os.WriteFile(real, []byte(`{"type":"session_meta","payload":{"id":"real1","cwd":"E:/apps/demo","source":"cli"}}`+"\n"+`{"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"修复首页加载慢"}]}}`+"\n"), 0o600)

	idx := NewCodexIndex(dir)
	list := idx.List(10)
	if len(list) != 1 || list[0].ID != "cdx_real1" {
		t.Fatalf("expected only real user session, got %+v", list)
	}
}
