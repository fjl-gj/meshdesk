package discovery

import (
	"os"
	"path/filepath"
	"testing"
)

func TestWorkBuddyIndexListAndLoad(t *testing.T) {
	root := t.TempDir()
	p := filepath.Join(root, "e-apps-demo", "wb-sess-1.jsonl")
	if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
		t.Fatal(err)
	}
	content := "" +
		`{"type":"session-meta","sessionId":"wb-sess-1","timestamp":1790519451000}` + "\n" +
		`{"type":"ai-title","aiTitle":"分析当前项目","sessionId":"wb-sess-1","cwd":"E:\\apps\\demo","timestamp":1790519452000}` + "\n" +
		`{"type":"reasoning","providerData":{"model":"gpt-6-astra"},"timestamp":1790519453000}` + "\n" +
		`{"type":"message","id":"m1","role":"user","timestamp":1790519454000,"content":[{"type":"input_text","text":"<system-reminder>ctx</system-reminder>\n请总结项目结构"}]}` + "\n" +
		`{"type":"message","id":"m2","role":"assistant","timestamp":1790519455000,"content":[{"type":"output_text","text":"项目包含前端与后端两个模块。"}]}` + "\n"
	if err := os.WriteFile(p, []byte(content), 0o600); err != nil {
		t.Fatal(err)
	}

	idx := NewWorkBuddyIndex(root)
	list := idx.List(10)
	if len(list) != 1 {
		t.Fatalf("expected 1 workbuddy session, got %d", len(list))
	}
	if list[0].ID != "wb_wb-sess-1" || list[0].Title != "分析当前项目" || list[0].Model != "gpt-6-astra" || list[0].ProjectName != "demo" {
		t.Fatalf("unexpected summary: %+v", list[0])
	}
	det, err := idx.Load("wb-sess-1")
	if err != nil {
		t.Fatalf("Load failed: %v", err)
	}
	if len(det.Messages) != 2 || det.Messages[0].Content != "请总结项目结构" || det.Messages[1].Content != "项目包含前端与后端两个模块。" {
		t.Fatalf("unexpected messages: %+v", det.Messages)
	}
}
