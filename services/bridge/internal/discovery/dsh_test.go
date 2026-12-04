package discovery

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/klauspost/compress/zstd"
)

func writeConcatZstd(t *testing.T, path string, frames []string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	f, err := os.Create(path)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	for _, fr := range frames {
		enc, err := zstd.NewWriter(f)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := enc.Write([]byte(fr + "\n")); err != nil {
			t.Fatal(err)
		}
		if err := enc.Close(); err != nil {
			t.Fatal(err)
		}
	}
}

func TestDshIndexListAndLoadConcatZstd(t *testing.T) {
	root := t.TempDir()
	mainFile := filepath.Join(root, "--ws--", "session-abc", "session.v4.jsonl.zstd")
	writeConcatZstd(t, mainFile, []string{
		`{"type":"session","version":4,"id":"session-abc","createdAt":1793000000000,"cwd":"E:\\apps\\demo","delegationDepth":0}`,
		`{"type":"model/selection","time":1793000001000,"data":{"provider":"deepseek-official","model":"deepseek-flash","reasoningEffort":"high"}}`,
		`{"type":"session/title","time":1793000002000,"data":{"title":"优化调度器"}}`,
		`{"type":"user/message","time":1793000003000,"data":{"id":"u1","content":[{"type":"text","text":"请检查调度锁"}],"source":{"kind":"user"}}}`,
		`{"type":"user/message","time":1793000003500,"data":{"id":"u-sys","content":[{"type":"text","text":"approval changed"}],"source":{"kind":"user-approval"}}}`,
		`{"type":"assistant/message","time":1793000004000,"data":{"message":{"role":"assistant","content":[{"type":"reasoning","text":"thinking..."},{"type":"text","text":"已定位并修复锁竞争"}]}}}`,
	})
	subFile := filepath.Join(root, "--ws--", "session-sub", "session.v4.jsonl.zstd")
	writeConcatZstd(t, subFile, []string{
		`{"type":"session","version":4,"id":"session-sub","createdAt":1793000005000,"cwd":"E:\\apps\\demo","delegationDepth":1}`,
	})

	idx := NewDshIndex(root)
	list := idx.List(10)
	if len(list) != 1 {
		t.Fatalf("expected 1 main session (subagent filtered), got %d", len(list))
	}
	if list[0].ID != "dsh_session-abc" || list[0].Title != "优化调度器" || list[0].Model != "deepseek-flash" {
		t.Fatalf("unexpected summary: %+v", list[0])
	}

	det, err := idx.Load("session-abc")
	if err != nil {
		t.Fatalf("Load failed: %v", err)
	}
	if len(det.Messages) != 2 {
		t.Fatalf("expected 2 visible messages (approval/reasoning filtered), got %d: %+v", len(det.Messages), det.Messages)
	}
	if det.Messages[0].Role != "user" || det.Messages[0].Content != "请检查调度锁" {
		t.Fatalf("unexpected user msg: %+v", det.Messages[0])
	}
	if det.Messages[1].Role != "assistant" || det.Messages[1].Content != "已定位并修复锁竞争" {
		t.Fatalf("unexpected assistant msg: %+v", det.Messages[1])
	}
}
