package provider

import (
	"context"
	"encoding/json"
	"strings"
)

func codexApprovalPolicy(mode string) string {
	switch mode {
	case "full_access", "readonly":
		// A read-only turn also gets a read-only sandbox. Never ask for escalation.
		return "never"
	case "auto_edits":
		return "on-request"
	default:
		return "untrusted"
	}
}

type codexApprovalTurn struct {
	ctx              context.Context
	ready            chan struct{}
	thread, id, mode string
	approve          ApprovalHandler
}

func (t *codexApprovalTurn) allow(msg codexRPCMsg) bool {
	if t.mode == "readonly" || t.ctx.Err() != nil || t.thread != extractThreadID(msg.Params) {
		return false
	}
	var p struct {
		TurnID    string `json:"turnId"`
		Command   string
		Cwd       string
		GrantRoot string
		Reason    string
	}
	if json.Unmarshal(msg.Params, &p) != nil || p.TurnID == "" {
		return false
	}
	select {
	case <-t.ctx.Done():
		return false
	case <-t.ready:
	}
	if p.TurnID != t.id || t.ctx.Err() != nil {
		return false
	}
	if t.mode == "full_access" {
		return true
	}
	if t.approve == nil {
		return false
	}
	prompt := ApprovalPrompt{SessionID: t.thread, ProviderID: "codex", Title: "Codex 操作确认", Reason: p.Reason, RiskLevel: "critical"}
	switch msg.Method {
	case "item/commandExecution/requestApproval":
		prompt.Command = strings.TrimSpace(p.Command)
		if prompt.Command == "" {
			return false
		}
		if p.Cwd != "" {
			prompt.Command = p.Cwd + "\n" + prompt.Command
		}
		if prompt.Reason == "" {
			prompt.Reason = "Codex 请求执行命令"
		}
	case "item/fileChange/requestApproval":
		if p.GrantRoot != "" {
			prompt.Command = p.GrantRoot
		}
		if prompt.Reason == "" {
			prompt.Reason = "Codex 请求修改文件"
		}
		if p.GrantRoot == "" {
			prompt.RiskLevel = "high"
		}
	default:
		return false
	}
	ok, err := t.approve(t.ctx, prompt)
	return err == nil && ok && t.ctx.Err() == nil
}
