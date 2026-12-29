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
	// A developer's signing preferences, hooks and global ignores must not
	// participate in fixture creation or checkpoint operations.
	t.Setenv("GIT_CONFIG_GLOBAL", os.DevNull)
	t.Setenv("GIT_CONFIG_NOSYSTEM", "1")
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
		t.Fatalf("stage temporary fixture: %v", err)
	}
	if out, err := runGitCmd(ctx, dir, "commit", "-m", "init"); err != nil {
		t.Fatalf("commit temporary fixture: %v (%s)", err, out)
	}
	return dir
}

func TestWorktreeAndHiddenRefCheckpointRevert(t *testing.T) {
	ctx := context.Background()
	repo := canonicalDir(initTempGitRepo(t))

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
	s, _, _, _, _ := newPolicyFixture(t)
	s.allowedDirs = []string{repo}
	id := s.store.Create("codex", "checkpoint", wt.Path, "").ID
	review := reviewedWorktreeStatus(t, s, id).WorktreeReview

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
	plan, err := previewCheckpoint(ctx, wt.Path, cp.Ref)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := applyCheckpoint(ctx, wt.Path, "sess-1", restoreRequest{Ref: cp.Ref, Version: plan.Version, Mode: "overlay"}); err != nil {
		t.Fatalf("revertToGitCheckpoint failed: %v", err)
	}
	got, _ := os.ReadFile(targetFile)
	if strings.TrimSpace(string(got)) != "v2" {
		t.Fatalf("expected reverted content v2, got %q", string(got))
	}

	// A restored but uncommitted checkpoint is still local work.
	if _, err := removeGitWorktree(ctx, repo, wt.Path, id, review, func() bool { return true }); err == nil || !strings.Contains(err.Error(), "未提交") {
		t.Fatalf("expected uncommitted checkpoint changes to block cleanup: %v", err)
	}
	if got, err := os.ReadFile(targetFile); err != nil || string(got) != "v2\n" {
		t.Fatalf("lost restored file %q: %v", got, err)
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

func TestProjectCheckpointScopeAndStaging(t *testing.T) {
	ctx := context.Background()
	dir := initTempGitRepo(t)
	git := func(args ...string) string {
		v, err := runGitCmd(ctx, dir, args...)
		if err != nil {
			t.Fatal(err)
		}
		return v
	}
	write := func(name, content string) {
		if err := os.WriteFile(filepath.Join(dir, name), []byte(content), 0600); err != nil {
			t.Fatal(err)
		}
	}
	expect := func(name, content string) {
		b, err := os.ReadFile(filepath.Join(dir, name))
		if err != nil || strings.TrimSpace(string(b)) != content {
			t.Fatal(name, string(b), err)
		}
	}
	write("space [1].txt", "original")
	cp, err := captureGitCheckpoint(ctx, dir, "test", "start")
	if err != nil {
		t.Fatal(err)
	}
	write("main.txt", "staged")
	write("added.txt", "new")
	git("add", "--", "main.txt", "added.txt")
	staged := git("write-tree")
	head := git("rev-parse", "HEAD")
	write("main.txt", "later")
	write("other.txt", "untouched")
	if err = os.Remove(filepath.Join(dir, "space [1].txt")); err != nil {
		t.Fatal(err)
	}
	preview := func() restorePreview {
		p, err := previewCheckpoint(ctx, dir, cp.Ref)
		if err != nil {
			t.Fatal(err)
		}
		return p
	}
	p := preview()
	if len(p.Changed) != 2 || len(p.Added) != 2 || len(p.Staged) != 2 {
		t.Fatalf("bad preview %+v", p)
	}
	req := restoreRequest{Ref: cp.Ref, Version: p.Version, Mode: "selected", Paths: []string{"main.txt"}}
	if _, err = applyCheckpoint(ctx, dir, "other", req); err == nil {
		t.Fatal("cross-session restore")
	}
	write("main.txt", "concurrent")
	if _, err = applyCheckpoint(ctx, dir, "test", req); err == nil {
		t.Fatal("stale preview accepted")
	}
	req.Version = preview().Version
	backup, err := applyCheckpoint(ctx, dir, "test", req)
	if err != nil {
		t.Fatal(err)
	}
	expect("main.txt", "v1")
	expect("added.txt", "new")
	expect("other.txt", "untouched")
	if _, err = os.Stat(filepath.Join(dir, "space [1].txt")); !os.IsNotExist(err) {
		t.Fatal("unselected file restored")
	}
	if git("show", backup+":main.txt") != "concurrent" || git("rev-parse", strings.Replace(backup, "/checkpoints/", "/index-backups/", 1)) != staged {
		t.Fatal("missing backup")
	}
	req.Version = preview().Version
	req.Mode = "full"
	if _, err = applyCheckpoint(ctx, dir, "test", req); err != nil {
		t.Fatal(err)
	}
	expect("space [1].txt", "original")
	if git("write-tree") != staged || git("rev-parse", "HEAD") != head {
		t.Fatal("index or branch changed")
	}
	if remain := preview(); len(remain.Changed)+len(remain.Added) != 0 {
		t.Fatal("incomplete restore", remain)
	}
}

func TestProjectNestedCheckpoint(t *testing.T) {
	ctx := context.Background()
	root := initTempGitRepo(t)
	dir := filepath.Join(root, "nested")
	if err := os.Mkdir(dir, 0700); err != nil {
		t.Fatal(err)
	}
	write := func(path, content string) {
		if err := os.WriteFile(path, []byte(content), 0600); err != nil {
			t.Fatal(err)
		}
	}
	file, sibling := filepath.Join(dir, "main.txt"), filepath.Join(root, "main.txt")
	write(file, "nested original")
	cp, err := captureGitCheckpoint(ctx, dir, "nested", "start")
	if err != nil {
		t.Fatal(err)
	}
	write(file, "nested edit")
	write(sibling, "outside edit")
	if _, err = runGitCmd(ctx, root, "add", "--", "main.txt"); err != nil {
		t.Fatal(err)
	}
	p, err := previewCheckpoint(ctx, dir, cp.Ref)
	if err != nil || len(p.Changed) != 1 || p.Changed[0] != "main.txt" || len(p.Staged) != 0 {
		t.Fatalf("preview %+v, %v", p, err)
	}
	req := restoreRequest{Ref: cp.Ref, Version: p.Version, Mode: "selected", Paths: []string{"../main.txt"}}
	if _, err = applyCheckpoint(ctx, dir, "nested", req); err == nil {
		t.Fatal("outside path accepted")
	}
	req.Paths = []string{"main.txt"}
	if _, err = applyCheckpoint(ctx, dir, "nested", req); err != nil {
		t.Fatal(err)
	}
	for path, want := range map[string]string{file: "nested original", sibling: "outside edit"} {
		if data, err := os.ReadFile(path); err != nil || string(data) != want {
			t.Fatal("wrong file restored", path, string(data), err)
		}
	}
}
