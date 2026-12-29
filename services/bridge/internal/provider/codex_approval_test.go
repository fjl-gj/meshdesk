package provider

import (
	"context"
	"encoding/json"
	"testing"
)

func TestProjectCodexTurnApproval(t *testing.T) {
	for mode, policy := range map[string]string{"supervised": "untrusted", "readonly": "never", "auto_edits": "on-request", "full_access": "never", "": "untrusted"} {
		if got := codexApprovalPolicy(mode); got != policy {
			t.Fatalf("%s: %s", mode, got)
		}
		ctx, cancel := context.WithCancel(context.Background())
		calls := 0
		turn := codexApprovalTurn{ctx: ctx, thread: "A", id: "turn-1", mode: mode, ready: make(chan struct{}), approve: func(ctx context.Context, p ApprovalPrompt) (bool, error) {
			calls++
			if p.SessionID != "A" || p.ProviderID != "codex" || p.Command != "example" || p.RiskLevel != "critical" {
				t.Errorf("wrong approval %v", p)
			}
			return true, nil
		}}
		close(turn.ready)
		msg := codexRPCMsg{Method: "item/commandExecution/requestApproval", Params: json.RawMessage(`{"threadId":"A","turnId":"turn-1","command":"example"}`)}
		if turn.allow(msg) != (mode != "readonly") {
			t.Errorf("wrong decision for %s", mode)
		}
		if (calls == 1) != (mode != "readonly" && mode != "full_access") {
			t.Errorf("approval count %d in %s", calls, mode)
		}
		for _, params := range []string{`{"threadId":"B","turnId":"turn-1"}`, `{"threadId":"A","turnId":"turn-2"}`, `{"threadId":"A"}`} {
			if turn.allow(codexRPCMsg{Method: msg.Method, Params: json.RawMessage(params)}) {
				t.Error("approved a different turn")
			}
		}
		cancel()
		if turn.allow(msg) {
			t.Error("approved after cancellation")
		}
	}
}

func TestProjectCodexApprovalRespectsRejectionAndRevocation(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	turn := codexApprovalTurn{ctx: ctx, thread: "A", id: "1", mode: "supervised", ready: make(chan struct{})}
	close(turn.ready)
	msg := codexRPCMsg{Method: "item/fileChange/requestApproval", Params: json.RawMessage(`{"threadId":"A","turnId":"1","grantRoot":"other"}`)}
	if turn.allow(msg) {
		t.Fatal("approved without broker")
	}
	turn.approve = func(_ context.Context, p ApprovalPrompt) (bool, error) {
		if p.RiskLevel != "critical" {
			t.Error("external write not critical")
		}
		return false, nil
	}
	if turn.allow(msg) {
		t.Fatal("ignored broker rejection")
	}
	turn.approve = func(_ context.Context, p ApprovalPrompt) (bool, error) { cancel(); return true, nil }
	if turn.allow(msg) {
		t.Fatal("ignored revocation")
	}
}
