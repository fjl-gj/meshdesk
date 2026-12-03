package provider

import (
	"regexp"
	"strings"
	"sync"
)

type riskRule struct {
	re     *regexp.Regexp
	level  string
	reason string
}

var highRiskRules = []riskRule{
	{regexp.MustCompile(`(?i)\brm\s+-[a-z]*r[a-z]*f\b|\brm\s+-[a-z]*f[a-z]*r\b`), "critical", "强制递归删除文件 (rm -rf)"},
	{regexp.MustCompile(`(?i)\bremove-item\b[^\n]*-recurse[^\n]*-force|\bdel\s+/f\s+/s\s+/q\b`), "critical", "强制递归删除目录 (Remove-Item / del)"},
	{regexp.MustCompile(`(?i)\bgit\s+push\b[^\n]*(--force|-f\b|--force-with-lease)`), "high", "强制推送覆盖远端分支 (git push --force)"},
	{regexp.MustCompile(`(?i)\bgit\s+reset\s+--hard\b`), "high", "强制重置工作区丢弃本地改动 (git reset --hard)"},
	{regexp.MustCompile(`(?i)\bgit\s+clean\s+-[a-z]*f`), "high", "永久清理未跟踪文件 (git clean -f)"},
	{regexp.MustCompile(`(?i)\b(drop\s+database|drop\s+table|truncate\s+table)\b`), "critical", "破坏性数据库表/库删除操作 (DROP/TRUNCATE)"},
	{regexp.MustCompile(`(?i)\bkubectl\s+delete\b`), "high", "删除 Kubernetes 资源 (kubectl delete)"},
	{regexp.MustCompile(`(?i)\bdocker\s+system\s+prune\b`), "high", "清理 Docker 镜像与容器数据 (docker system prune)"},
	{regexp.MustCompile(`(?i)\b(mkfs\.|dd\s+if=|format\s+[a-z]:)`), "critical", "磁盘格式化或底层覆写命令"},
	{regexp.MustCompile(`(?i)\b(shutdown|reboot)\b(\s+[-/]|$)`), "critical", "系统关机或重启命令"},
	{regexp.MustCompile(`(?i)\bchmod\s+-R\s+777\b`), "high", "递归放开全目录 777 权限"},
}

// EvaluateHighRisk checks whether a command or prompt contains destructive
// high-risk operations that should pause for explicit HITL confirmation.
func EvaluateHighRisk(text string) (matched bool, level string, reason string) {
	s := strings.TrimSpace(text)
	if s == "" {
		return false, "", ""
	}
	for _, r := range highRiskRules {
		if r.re.MatchString(s) {
			return true, r.level, r.reason
		}
	}
	return false, "", ""
}

var (
	acpApprovalMu sync.RWMutex
	acpApprovalFn ApprovalHandler
)

// SetACPApprovalHandler registers the Bridge HITL broker for ACP permission requests.
func SetACPApprovalHandler(fn ApprovalHandler) {
	acpApprovalMu.Lock()
	acpApprovalFn = fn
	acpApprovalMu.Unlock()
}

func getACPApprovalHandler() ApprovalHandler {
	acpApprovalMu.RLock()
	fn := acpApprovalFn
	acpApprovalMu.RUnlock()
	return fn
}
