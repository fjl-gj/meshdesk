package weixinbot

import (
	"strings"
	"testing"
)

func TestFormatForWeChatCleansMarkdownTablesAndFoldsLongCode(t *testing.T) {
	raw := "### 修复结论\n\n已修复 **重连问题**，改动如下：\n\n" +
		"| 模块 | 状态 |\n|---|---|\n| Bridge | 已通过 |\n| Mobile | 已通过 |\n\n" +
		"```go\n" +
		"line1 := 1\nline2 := 2\nline3 := 3\nline4 := 4\nline5 := 5\n" +
		"line6 := 6\nline7 := 7\nline8 := 8\nline9 := 9\nline10 := 10\n" +
		"```\n" +
		strings.Repeat("这是一段详细的排查说明与验证记录，用于测试一屏摘要截断与分页展开能力。\n", 25)

	fr := formatForWeChat(raw)
	if !strings.Contains(fr.Summary, "【修复结论】") {
		t.Fatalf("expected heading conversion, got: %s", fr.Summary)
	}
	if strings.Contains(fr.Summary, "**") || strings.Contains(fr.Summary, "|---|") {
		t.Fatalf("expected clean markdown/table removal, got: %s", fr.Summary)
	}
	if !strings.Contains(fr.Summary, "模块：Bridge ｜ 状态：已通过") {
		t.Fatalf("expected bulletized table row, got: %s", fr.Summary)
	}
	if fr.FoldedCodes != 1 || len(fr.CodeBlocks) != 1 || !strings.Contains(fr.Summary, "[代码块 #1 · go · 10 行]") {
		t.Fatalf("expected folded long code block, got folded=%d blocks=%d summary=%s", fr.FoldedCodes, len(fr.CodeBlocks), fr.Summary)
	}
	if !fr.Truncated {
		t.Fatalf("expected long text to be truncated into 1-screen summary")
	}

	// Test pagination & code extraction on Manager
	mgr := NewManager("", nil)
	mgr.saveReplyArchive("📍 [PC]\n", fr)
	p1 := mgr.handleViewFull(true)
	if !strings.Contains(p1, "第 1/") || !strings.Contains(p1, "回复「下一页」继续") {
		t.Fatalf("unexpected page 1: %s", p1)
	}
	p2 := mgr.handleViewFull(false)
	if !strings.Contains(p2, "第 2/") {
		t.Fatalf("unexpected page 2: %s", p2)
	}
	codeOut := mgr.handleViewCode([]string{"1"})
	if !strings.Contains(codeOut, "【代码块 #1 · go · 10 行】") || !strings.Contains(codeOut, "line10 := 10") {
		t.Fatalf("unexpected code extract: %s", codeOut)
	}
}
