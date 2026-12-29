package messaging

import "strings"

// Control normalizes only reserved commands. Ordinary prompts (including code
// and pasted multi-line text) must remain byte-for-byte unchanged.
func Control(text string) (kind, arg string) {
	cmd := strings.TrimSpace(strings.ToLower(text))
	switch cmd {
	case "进度", "当前进度", "查进度", "查看进度", "当前进度怎么样", "查看当前进度", "任务进度", "进度如何", "看看进度", "/status", "状态":
		return "progress", ""
	case "全部进度", "所有进度", "整体进度", "查看全部进度":
		return "running", ""
	case "清空队列", "清队列", "撤回排队", "取消排队", "/clearqueue":
		return "queue", ""
	}
	for _, prefix := range []string{"停止当前任务", "停止当前", "停止任务", "取消任务", "停止", "/stop", "stop", "/cancel"} {
		rest, ok := strings.CutPrefix(cmd, prefix)
		if !ok {
			continue
		}
		if prefix == "stop" && len(rest) > 0 && rest[0] >= 'a' && rest[0] <= 'z' {
			continue
		}
		arg := IndexArg(rest)
		if rest != "" && (arg == "" || strings.Trim(arg, "0123456789") != "") {
			return "invalid", ""
		}
		return "stop", arg
	}
	return "", ""
}

func IndexArg(arg string) string {
	arg = strings.Map(func(r rune) rune {
		if r >= '０' && r <= '９' {
			return '0' + r - '０'
		}
		if r == '＃' {
			return '#'
		}
		return r
	}, strings.TrimSpace(arg))
	return strings.TrimSpace(strings.TrimPrefix(arg, "#"))
}
