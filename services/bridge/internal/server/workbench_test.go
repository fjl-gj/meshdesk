package server

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
)

func initTempGitRepo(t *testing.T) string {
	t.Helper()
	dir := t.TempDir()
	ctx := context.Background()
	for _, args := range [][]string{
		{"init"},
		{"config", "user.name", "Tester"},
		{"config", "user.email", "tester@example.com"},
	} {
		if _, err := runGitCmd(ctx, dir, args...); err != nil {
			t.Fatalf("git %v failed: %v", args, err)
		}
	}
	if err := os.WriteFile(filepath.Join(dir, "main.txt"), []byte("v1\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if _, err := runGitCmd(ctx, dir, "add", "-A"); err != nil {
		t.Fatal(err)
	}
	if _, err := runGitCmd(ctx, dir, "commit", "-m", "init"); err != nil {
		t.Fatal(err)
	}
	return dir
}

func TestWorktreeAndHiddenRefCheckpointRevert(t *testing.T) {
	ctx := context.Background()
	repo := initTempGitRepo(t)

	// 1. Create isolated Git worktree
	wt, err := createGitWorktree(ctx, repo, "feat/t3-bench")
	if err != nil {
		t.Fatalf("createGitWorktree failed: %v", err)
	}
	if wt.Branch != "feat/t3-bench" || !strings.Contains(filepath.ToSlash(wt.Path), "/.meshdesk-worktrees/") {
		t.Fatalf("unexpected worktree: %+v", wt)
	}
	wts, err := listGitWorktrees(ctx, repo)
	if err != nil || len(wts) < 2 {
		t.Fatalf("expected >=2 worktrees, got %d (err=%v)", len(wts), err)
	}

	// 2. Capture hidden checkpoint after modifying main.txt to v2, then overwrite to v3 and revert to v2
	targetFile := filepath.Join(wt.Path, "main.txt")
	_ = os.WriteFile(targetFile, []byte("v2\n"), 0o644)
	cp, err := captureGitCheckpoint(ctx, wt.Path, "sess-1", "after v2")
	if err != nil || !strings.HasPrefix(cp.Ref, "refs/meshdesk/checkpoints/sess-1/") {
		t.Fatalf("captureGitCheckpoint failed: cp=%+v err=%v", cp, err)
	}
	cps := listGitCheckpoints(ctx, wt.Path, "sess-1")
	if len(cps) != 1 || cps[0].Summary != "after v2" {
		t.Fatalf("listGitCheckpoints unexpected: %+v", cps)
	}

	_ = os.WriteFile(targetFile, []byte("v3-broken\n"), 0o644)
	if err := revertToGitCheckpoint(ctx, wt.Path, cp.Ref); err != nil {
		t.Fatalf("revertToGitCheckpoint failed: %v", err)
	}
	got, _ := os.ReadFile(targetFile)
	if strings.TrimSpace(string(got)) != "v2" {
		t.Fatalf("expected reverted content v2, got %q", string(got))
	}

	// 3. Remove worktree safely
	if err := removeGitWorktree(ctx, repo, wt.Path, true); err != nil {
		t.Fatalf("removeGitWorktree failed: %v", err)
	}
}

func TestPermissionModesAndEventReplay(t *testing.T) {
	srv := New("", nil, "test", nil, nil, nil)

	// Full access auto-approves everything
	srv.SetSessionPermissionMode("s-full", "full_access")
	ok, err := srv.requestApproval(context.Background(), provider.ApprovalPrompt{SessionID: "s-full", RiskLevel: "critical", Command: "rm -rf tmp"})
	if err != nil || !ok {
		t.Fatalf("full_access should auto-approve, got ok=%v err=%v", ok, err)
	}

	// Auto-edits auto-approves non-critical risk
	srv.SetSessionPermissionMode("s-auto", "auto_edits")
	ok, err = srv.requestApproval(context.Background(), provider.ApprovalPrompt{SessionID: "s-auto", RiskLevel: "high", Command: "edit file"})
	if err != nil || !ok {
		t.Fatalf("auto_edits should auto-approve non-critical, got ok=%v err=%v", ok, err)
	}

	// Event bus incremental replay
	bus := srv.bus()
	bus.publish(HubEvent{Type: "e1", SessionID: "s1"})
	bus.publish(HubEvent{Type: "e2", SessionID: "s1"})
	bus.publish(HubEvent{Type: "e3", SessionID: "s1"})
	missed := bus.eventsSince(1)
	if len(missed) != 2 || missed[0].Type != "e2" || missed[1].Type != "e3" {
		t.Fatalf("unexpected replay events: %+v", missed)
	}
}
