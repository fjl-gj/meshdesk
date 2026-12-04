package server

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestValidateRelGitPath(t *testing.T) {
	bad := []string{"", "../secret.txt", "a/../../b", "/etc/passwd", "-rf", "a\x00b"}
	for _, p := range bad {
		if _, err := validateRelGitPath(p); err == nil {
			t.Fatalf("expected error for invalid path %q", p)
		}
	}
	ok, err := validateRelGitPath(`src\main.go`)
	if err != nil || ok != "src/main.go" {
		t.Fatalf("unexpected normalize result: %q err=%v", ok, err)
	}
}

func TestGitStatusDiffAndDiscard(t *testing.T) {
	ctx := context.Background()
	dir := t.TempDir()

	if _, err := runGitCmd(ctx, dir, "init"); err != nil {
		t.Skipf("git unavailable: %v", err)
	}
	_, _ = runGitCmd(ctx, dir, "config", "user.email", "test@meshdesk.local")
	_, _ = runGitCmd(ctx, dir, "config", "user.name", "MeshDesk Test")

	tracked := filepath.Join(dir, "hello.txt")
	if err := os.WriteFile(tracked, []byte("line1\nline2\n"), 0644); err != nil {
		t.Fatal(err)
	}
	if _, err := runGitCmd(ctx, dir, "add", "hello.txt"); err != nil {
		t.Fatal(err)
	}
	if _, err := runGitCmd(ctx, dir, "commit", "-m", "init"); err != nil {
		t.Fatal(err)
	}

	// Modify tracked file + add untracked file.
	if err := os.WriteFile(tracked, []byte("line1\nline2-edited\nline3\n"), 0644); err != nil {
		t.Fatal(err)
	}
	untracked := filepath.Join(dir, "new_file.txt")
	if err := os.WriteFile(untracked, []byte("brand new\n"), 0644); err != nil {
		t.Fatal(err)
	}

	st := collectGitStatus(ctx, dir)
	if !st.IsGitRepo || len(st.Files) != 2 {
		t.Fatalf("expected 2 changes in git repo, got %+v", st)
	}

	diff, trunc, err := collectGitFileDiff(ctx, dir, "hello.txt", false)
	if err != nil || trunc || !strings.Contains(diff, "+line2-edited") {
		t.Fatalf("unexpected tracked diff: err=%v trunc=%v diff=%q", err, trunc, diff)
	}
	uDiff, _, err := collectGitFileDiff(ctx, dir, "new_file.txt", true)
	if err != nil || !strings.Contains(uDiff, "+brand new") {
		t.Fatalf("unexpected untracked diff: err=%v diff=%q", err, uDiff)
	}

	if err := discardGitFile(ctx, dir, "hello.txt", false); err != nil {
		t.Fatalf("discard tracked failed: %v", err)
	}
	if err := discardGitFile(ctx, dir, "new_file.txt", true); err != nil {
		t.Fatalf("discard untracked failed: %v", err)
	}
	after := collectGitStatus(ctx, dir)
	if len(after.Files) != 0 {
		t.Fatalf("expected clean working tree after discard, got %+v", after.Files)
	}
}

func TestGitCommitSelectedFiles(t *testing.T) {
	ctx := context.Background()
	dir := t.TempDir()
	if _, err := runGitCmd(ctx, dir, "init"); err != nil {
		t.Skipf("git unavailable: %v", err)
	}
	_, _ = runGitCmd(ctx, dir, "config", "user.email", "test@meshdesk.local")
	_, _ = runGitCmd(ctx, dir, "config", "user.name", "MeshDesk Test")

	if err := os.WriteFile(filepath.Join(dir, "a.txt"), []byte("hello\n"), 0644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "b.txt"), []byte("world\n"), 0644); err != nil {
		t.Fatal(err)
	}
	hash, err := commitGitChanges(ctx, dir, "feat: add a.txt", []string{"a.txt"}, false)
	if err != nil || hash == "" {
		t.Fatalf("expected commit hash, got hash=%q err=%v", hash, err)
	}
	after := collectGitStatus(ctx, dir)
	if len(after.Files) != 1 || after.Files[0].Path != "b.txt" {
		t.Fatalf("expected only b.txt remaining, got %+v", after.Files)
	}
	if _, err := commitGitChanges(ctx, dir, "", nil, true); err == nil {
		t.Fatalf("expected error on empty commit message")
	}
}
