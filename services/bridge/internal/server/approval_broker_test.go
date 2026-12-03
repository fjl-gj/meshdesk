package server

import (
	"context"
	"testing"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
)

func TestEvaluateHighRiskPatterns(t *testing.T) {
	risky := []string{
		"请帮我执行 rm -rf ./build 清理一下",
		"git push --force origin main",
		"git reset --hard HEAD~2",
		"DROP TABLE users;",
		"kubectl delete deployment prod-api",
	}
	for _, s := range risky {
		ok, lvl, reason := provider.EvaluateHighRisk(s)
		if !ok || lvl == "" || reason == "" {
			t.Fatalf("expected high risk for %q, got ok=%v lvl=%q", s, ok, lvl)
		}
	}
	safe := []string{
		"帮我运行 go test ./... 并总结改动",
		"git status 和 git diff 看一下",
		"请优化登录页面的按钮样式",
	}
	for _, s := range safe {
		if ok, _, _ := provider.EvaluateHighRisk(s); ok {
			t.Fatalf("did not expect high risk for safe prompt %q", s)
		}
	}
}

func TestApprovalBrokerApproveAndRejectFlow(t *testing.T) {
	s := &Server{}
	evCh, unsub := s.bus().subscribe()
	defer unsub()

	resCh := make(chan bool, 1)
	go func() {
		ok, err := s.requestApproval(context.Background(), provider.ApprovalPrompt{
			SessionID: "sess-hitl",
			Title:     "危险命令",
			Reason:    "强制推送",
			Command:   "git push --force",
			RiskLevel: "high",
		})
		if err != nil {
			t.Errorf("unexpected error: %v", err)
		}
		resCh <- ok
	}()

	select {
	case evt := <-evCh:
		if evt.Type != "approval_requested" || evt.SessionID != "sess-hitl" {
			t.Fatalf("unexpected hub event: %+v", evt)
		}
	case <-time.After(time.Second):
		t.Fatal("timeout waiting for approval_requested")
	}

	items := s.listPendingApprovals()
	if len(items) != 1 || items[0].SessionID != "sess-hitl" {
		t.Fatalf("expected 1 pending approval, got %+v", items)
	}
	if _, ok := s.decideApproval(items[0].ID, true); !ok {
		t.Fatal("decideApproval failed")
	}

	select {
	case approved := <-resCh:
		if !approved {
			t.Fatal("expected approved=true")
		}
	case <-time.After(time.Second):
		t.Fatal("timeout waiting for approval decision")
	}
	if rem := s.listPendingApprovals(); len(rem) != 0 {
		t.Fatalf("expected 0 pending approvals after decide, got %+v", rem)
	}
}
