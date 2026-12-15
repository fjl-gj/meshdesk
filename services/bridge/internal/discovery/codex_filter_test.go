package discovery

import (
	"os"
	"path/filepath"
	"testing"
)

func TestCodexSkipsRecommendedPluginsAndSystemXML(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "rollout-demo.jsonl")
	raw := `{"type":"session_meta","payload":{"id":"t123","cwd":"/tmp/demo","source":"cli"}}` + "\n" +
		`{"type":"turn_context","payload":{"model":"gpt-5.4","cwd":"/tmp/demo"}}` + "\n" +
		`{"type":"response_item","payload":{"type":"message","role":"user","content":[{"text":"<recommended_plugins>\nfoo\n</recommended_plugins>"},{"text":"<external_codex_apps_open_page>\nbar\n</external_codex_apps_open_page>"}]}}` + "\n" +
		`{"type":"event_msg","payload":{"type":"user_message","message":"帮我修复登录接口报错"}}` + "\n" +
		`{"type":"response_item","payload":{"type":"message","role":"user","content":[{"text":"帮我修复登录接口报错"}]}}` + "\n" +
		`{"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"text":"已定位并修复。\n\n::browser-complete{title=\"Verified\"}\n<oai-mem-citation>\n<citation_entries>MEMORY.md:1</citation_entries>\n</oai-mem-citation>"}]}}` + "\n"
	if err := os.WriteFile(path, []byte(raw), 0o600); err != nil {
		t.Fatal(err)
	}
	id, cwd, title, model, originForm, skip := peekCodexHeader(path)
	if skip || id != "t123" || cwd != "/tmp/demo" || model != "gpt-5.4" || originForm != "cli" {
		t.Fatalf("unexpected header: id=%q cwd=%q model=%q origin=%q skip=%v", id, cwd, model, originForm, skip)
	}
	if title != "帮我修复登录接口报错" {
		t.Fatalf("expected real prompt title, got %q", title)
	}
	_, _, _, msgs := parseCodexSession(path)
	if len(msgs) != 2 || msgs[0].Content != "帮我修复登录接口报错" || msgs[1].Content != "已定位并修复。" {
		t.Fatalf("expected 2 clean messages without oai-mem-citation, got %+v", msgs)
	}
}
