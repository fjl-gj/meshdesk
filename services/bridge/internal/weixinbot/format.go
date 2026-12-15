package weixinbot

import (
	"fmt"
	"regexp"
	"strings"
)

type codeBlock struct {
	Lang  string
	Lines int
	Body  string
}

type formattedReply struct {
	Summary     string
	CleanFull   string
	CodeBlocks  []codeBlock
	RawLen      int
	Truncated   bool
	FoldedCodes int
}

var (
	reHeading    = regexp.MustCompile(`(?m)^#{1,6}\s+(.+?)\s*$`)
	reBold       = regexp.MustCompile(`\*\*(.+?)\*\*|__(.+?)__`)
	reInlineCode = regexp.MustCompile("`([^`\n]+)`")
	reMdLink     = regexp.MustCompile(`\[([^\]]+)\]\((https?://[^)]+)\)`)
	reHr         = regexp.MustCompile(`(?m)^\s*([-*_]){3,}\s*$`)
	reMultiBlank = regexp.MustCompile(`\n{3,}`)
)

const (
	wxSummaryMaxRunes = 580
	wxPageMaxRunes    = 720
)

func formatForWeChat(raw string) formattedReply {
	raw = strings.ReplaceAll(strings.TrimSpace(raw), "\r\n", "\n")
	res := formattedReply{RawLen: len([]rune(raw))}
	if raw == "" {
		res.Summary = "（已完成，无文本输出）"
		res.CleanFull = res.Summary
		return res
	}

	// 1. Extract fenced code blocks; collapse long blocks in summary view.
	lines := strings.Split(raw, "\n")
	var sumLines, fullLines []string
	inCode := false
	codeLang := ""
	var codeBuf []string

	flushCode := func() {
		body := strings.TrimRight(strings.Join(codeBuf, "\n"), "\n")
		nLines := len(codeBuf)
		cb := codeBlock{Lang: codeLang, Lines: nLines, Body: body}
		res.CodeBlocks = append(res.CodeBlocks, cb)
		idx := len(res.CodeBlocks)
		langLbl := codeLang
		if langLbl == "" {
			langLbl = "code"
		}
		if nLines <= 8 && len([]rune(body)) <= 300 {
			sumLines = append(sumLines, body)
		} else {
			res.FoldedCodes++
			sumLines = append(sumLines, fmt.Sprintf("[代码块 #%d · %s · %d 行]", idx, langLbl, nLines))
		}
		fullLines = append(fullLines, fmt.Sprintf("── 代码 #%d (%s, %d行) ──\n%s\n──────────", idx, langLbl, nLines, body))
	}

	for _, ln := range lines {
		trim := strings.TrimSpace(ln)
		if strings.HasPrefix(trim, "```") {
			if !inCode {
				inCode = true
				codeLang = strings.TrimSpace(strings.TrimPrefix(trim, "```"))
				codeBuf = nil
			} else {
				flushCode()
				inCode = false
				codeLang = ""
				codeBuf = nil
			}
			continue
		}
		if inCode {
			codeBuf = append(codeBuf, ln)
		} else {
			sumLines = append(sumLines, ln)
			fullLines = append(fullLines, ln)
		}
	}
	if inCode && len(codeBuf) > 0 {
		flushCode()
	}

	cleanSum := cleanMarkdownText(convertMarkdownTables(strings.Join(sumLines, "\n")))
	res.CleanFull = cleanMarkdownText(convertMarkdownTables(strings.Join(fullLines, "\n")))

	sumRunes := []rune(cleanSum)
	if len(sumRunes) > wxSummaryMaxRunes {
		res.Truncated = true
		cut := string(sumRunes[:wxSummaryMaxRunes])
		if nl := strings.LastIndex(cut, "\n"); nl > len(cut)/2 {
			cut = cut[:nl]
		}
		cleanSum = strings.TrimSpace(cut) + "\n…"
	}
	res.Summary = cleanSum
	return res
}

func cleanMarkdownText(s string) string {
	s = reHr.ReplaceAllString(s, "")
	s = reHeading.ReplaceAllString(s, "【$1】")
	s = reMdLink.ReplaceAllString(s, "$1 ($2)")
	s = reBold.ReplaceAllString(s, "$1$2")
	s = reInlineCode.ReplaceAllString(s, "$1")
	s = reMultiBlank.ReplaceAllString(s, "\n\n")
	return strings.TrimSpace(s)
}
