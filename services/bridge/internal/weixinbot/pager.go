package weixinbot

import (
	"fmt"
	"strconv"
	"strings"
)

type replyArchive struct {
	Header     string
	Pages      []string
	CodeBlocks []codeBlock
	NextPage   int // 1-based next page index
}

func convertMarkdownTables(s string) string {
	lines := strings.Split(s, "\n")
	out := make([]string, 0, len(lines))
	for i := 0; i < len(lines); i++ {
		if i+1 < len(lines) && isTableRow(lines[i]) && isTableSep(lines[i+1]) {
			headers := splitTableCells(lines[i])
			i += 2
			for i < len(lines) && isTableRow(lines[i]) {
				cells := splitTableCells(lines[i])
				var pairs []string
				for j, val := range cells {
					if val == "" {
						continue
					}
					if j < len(headers) && headers[j] != "" {
						pairs = append(pairs, headers[j]+"："+val)
					} else {
						pairs = append(pairs, val)
					}
				}
				if len(pairs) > 0 {
					out = append(out, "• "+strings.Join(pairs, " ｜ "))
				}
				i++
			}
			i--
			continue
		}
		out = append(out, lines[i])
	}
	return strings.Join(out, "\n")
}

func isTableRow(ln string) bool {
	t := strings.TrimSpace(ln)
	return strings.HasPrefix(t, "|") && strings.HasSuffix(t, "|") && strings.Count(t, "|") >= 2
}

func isTableSep(ln string) bool {
	t := strings.TrimSpace(ln)
	if !strings.Contains(t, "-") || !strings.Contains(t, "|") {
		return false
	}
	for _, r := range t {
		if r != '|' && r != '-' && r != ':' && r != ' ' {
			return false
		}
	}
	return true
}

func splitTableCells(ln string) []string {
	t := strings.Trim(strings.TrimSpace(ln), "|")
	raw := strings.Split(t, "|")
	out := make([]string, 0, len(raw))
	for _, c := range raw {
		out = append(out, strings.TrimSpace(c))
	}
	return out
}

func paginateText(s string, maxRunes int) []string {
	s = strings.TrimSpace(s)
	if s == "" {
		return nil
	}
	runes := []rune(s)
	if len(runes) <= maxRunes {
		return []string{s}
	}
	var pages []string
	for len(runes) > 0 {
		if len(runes) <= maxRunes {
			pages = append(pages, strings.TrimSpace(string(runes)))
			break
		}
		cut := maxRunes
		for i := maxRunes; i > maxRunes/2; i-- {
			if runes[i-1] == '\n' {
				cut = i
				break
			}
		}
		pages = append(pages, strings.TrimSpace(string(runes[:cut])))
		runes = runes[cut:]
	}
	return pages
}

func (m *Manager) saveReplyArchive(header string, fr formattedReply) {
	m.mu.Lock()
	m.lastReply = &replyArchive{
		Header:     header,
		Pages:      paginateText(fr.CleanFull, wxPageMaxRunes),
		CodeBlocks: fr.CodeBlocks,
		NextPage:   1,
	}
	m.mu.Unlock()
}

func (m *Manager) handleViewFull(reset bool) string {
	m.mu.Lock()
	arc := m.lastReply
	if arc == nil || len(arc.Pages) == 0 {
		m.mu.Unlock()
		return "暂无可展开的历史回复。"
	}
	if reset {
		arc.NextPage = 1
	}
	if arc.NextPage > len(arc.Pages) {
		m.mu.Unlock()
		return "已是最后一页；发送「全文」可从第 1 页重看。"
	}
	pageIdx := arc.NextPage
	total := len(arc.Pages)
	body := arc.Pages[pageIdx-1]
	arc.NextPage++
	m.mu.Unlock()

	footer := ""
	if pageIdx < total {
		footer = fmt.Sprintf("\n\n── 第 %d/%d 页｜回复「下一页」继续 ──", pageIdx, total)
	} else {
		footer = fmt.Sprintf("\n\n── 第 %d/%d 页（完）──", pageIdx, total)
	}
	return body + footer
}

func (m *Manager) handleViewCode(args []string) string {
	m.mu.Lock()
	arc := m.lastReply
	m.mu.Unlock()
	if arc == nil || len(arc.CodeBlocks) == 0 {
		return "最近一条回复中没有代码块。"
	}
	if len(args) >= 1 {
		if idx, err := strconv.Atoi(strings.TrimPrefix(strings.TrimSpace(args[0]), "#")); err == nil {
			if idx >= 1 && idx <= len(arc.CodeBlocks) {
				cb := arc.CodeBlocks[idx-1]
				return fmt.Sprintf("【代码块 #%d · %s · %d 行】\n%s", idx, cb.Lang, cb.Lines, cb.Body)
			}
			return fmt.Sprintf("共 %d 段代码，请输入 1~%d。", len(arc.CodeBlocks), len(arc.CodeBlocks))
		}
	}
	var sb strings.Builder
	for i, cb := range arc.CodeBlocks {
		if i > 0 {
			sb.WriteString("\n\n")
		}
		fmt.Fprintf(&sb, "【代码块 #%d · %s · %d 行】\n%s", i+1, cb.Lang, cb.Lines, cb.Body)
	}
	return sb.String()
}
