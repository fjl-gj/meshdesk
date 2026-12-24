package server

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestPreTurnCheckpointFirstEdit(t *testing.T) {
	ctx, s := context.Background(), &Server{}
	dir := initTempGitRepo(t)
	write := func(name, text string) {
		t.Helper()
		if err := os.WriteFile(filepath.Join(dir, name), []byte(text), 0600); err != nil {
			t.Fatal(err)
		}
	}
	git := func(args ...string) string {
		t.Helper()
		out, err := runGitCmd(ctx, dir, args...)
		if err != nil {
			t.Fatal(err)
		}
		return strings.TrimSpace(out)
	}
	write("main.txt", "staged")
	git("add", "main.txt")
	write("main.txt", "unstaged")
	write("notes.txt", "user notes")
	before := git("status", "--porcelain")
	for i := 0; i < 2; i++ {
		if err := s.capturePreTurnCheckpoint(ctx, "first", dir); err != nil {
			t.Fatal(err)
		}
	}
	entries := listGitCheckpoints(ctx, dir, "first")
	if len(entries) != 1 || git("status", "--porcelain") != before || git("show", ":main.txt") != "staged" {
		t.Fatalf("baseline changed Git state or duplicated refs: %+v", entries)
	}
	ref := entries[0].Ref
	if git("show", ref+":main.txt") != "unstaged" || git("show", ref+":notes.txt") != "user notes" {
		t.Fatal("missing worktree changes")
	}
	write("main.txt", "agent edit")
	if err := s.capturePreTurnCheckpoint(ctx, "first", dir); err != nil {
		t.Fatal(err)
	}
	if latest := listGitCheckpoints(ctx, dir, "first"); len(latest) != 2 || latest[1].Ref != ref {
		t.Fatalf("wrong order for consecutive edits: %+v", latest)
	}
	p, err := previewCheckpoint(ctx, dir, ref)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := applyCheckpoint(ctx, dir, "first", restoreRequest{Mode: "overlay", Version: p.Version, Ref: ref}); err != nil {
		t.Fatal(err)
	}
	if contents, err := os.ReadFile(filepath.Join(dir, "main.txt")); err != nil || string(contents) != "unstaged" || git("show", ":main.txt") != "staged" {
		t.Fatalf("first edit recovery failed: %q %v", contents, err)
	}
}

func TestPreTurnCheckpointDetectsBrokenGit(t *testing.T) {
	ctx, s, root := context.Background(), &Server{}, t.TempDir()
	dir := filepath.Join(root, "nested")
	if err := os.Mkdir(dir, 0700); err != nil {
		t.Fatal(err)
	}
	if err := s.capturePreTurnCheckpoint(ctx, "session", dir); err != nil {
		t.Fatalf("non-git project refused: %v", err)
	}
	if err := os.WriteFile(filepath.Join(root, ".git"), []byte("gitdir: missing"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := s.capturePreTurnCheckpoint(ctx, "session", dir); err == nil {
		t.Fatal("broken worktree treated as non-git project")
	}
}
