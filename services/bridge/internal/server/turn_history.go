package server

import (
	"context"
	"errors"
	"strings"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/store"
)

const grantChangedNotice = "授权已变化，任务已取消。请核对当前项目和设备权限。"

// Provider errors can contain command lines, credentials or local paths.
// Persist only a category and a next step, never an untrusted error string.
func failureNotice(err error) string {
	detail := strings.ToLower(err.Error())
	switch {
	case errors.Is(err, context.DeadlineExceeded), strings.Contains(detail, "timeout"),
		strings.Contains(detail, "timed out"), strings.Contains(detail, "超时"):
		return "执行超时，请先核对电脑端任务状态，避免重复执行。"
	case strings.Contains(detail, "permission denied"), strings.Contains(detail, "access denied"),
		strings.Contains(detail, "权限不足"):
		return "执行失败，请检查电脑端的文件和项目权限。"
	case strings.Contains(detail, "read failed"), strings.Contains(detail, "读取失败"),
		strings.Contains(detail, "no such file"):
		return "读取失败，请检查文件是否存在以及是否有读取权限。"
	case strings.Contains(detail, "connection"), strings.Contains(detail, "network"),
		strings.Contains(detail, "连接失败"):
		return "执行时连接中断，请检查电脑端网络并核对原会话。"
	default:
		return "智能体执行失败，请在电脑端核对本次任务的错误详情。"
	}
}

// Some providers only emit deltas before returning an empty or truncated
// TurnResult on cancellation. Replay text only, never thoughts or tool input.
func (r *detachedRun) partialReply(result string) string {
	r.mu.Lock()
	defer r.mu.Unlock()
	var b strings.Builder
	for _, e := range r.events {
		if e.Type == "delta" || e.Type == "text" {
			b.WriteString(e.Text)
		}
	}
	replay := b.String()
	if strings.HasPrefix(result, replay) {
		return result
	}
	return replay
}

// Only a Bridge-owned prompt which was durably recorded can receive a
// terminal receipt. A status notice cannot create or move a native binding.
func (s *Server) finishUnsuccessful(run *detachedRun, saved bool, event provider.StreamEvent, notice, partial string) {
	if saved {
		if partial != "" {
			notice = "【" + notice + " 仅保留部分回复】\n\n" + partial
		}
		if err := s.store.AppendTurnMessage(run.id, "", store.Message{
			Role: "assistant", Content: notice, RunID: run.runID, Outcome: event.Outcome,
		}); err != nil {
			event.Text += "。本次结果未保存，请核对电脑端，勿重复执行。"
		}
	}
	run.finish(event)
}
