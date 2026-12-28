package server

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

type gitTxnFixture struct {
	t      *testing.T
	dir    string
	s      *Server
	mobile bool
	id     string
	target *promptTarget
}

func runGitTxnClients(t *testing.T, test func(*testing.T, *gitTxnFixture)) {
	t.Helper()
	for _, client := range []string{"desktop", "mobile"} {
		dir := canonicalDir(initTempGitRepo(t))
		t.Run(client, func(t *testing.T) {
			t.Parallel()
			s, _, _, _, _ := newPolicyFixture(t)
			s.allowedDirs = []string{dir}
			id := s.store.Create("codex", "transaction", dir, "").ID
			d, _ := s.loadAnySession(id)
			test(t, &gitTxnFixture{t, dir, s, client == "mobile", id, &promptTarget{"codex", dir, d.OriginForm, id, "control"}})
		})
	}
}

func (g *gitTxnFixture) git(args ...string) string {
	g.t.Helper()
	o, err := runGitCmd(g.t.Context(), g.dir, args...)
	if err != nil {
		g.t.Fatal(args, err)
	}
	return strings.TrimRight(o, "\r\n")
}

func (g *gitTxnFixture) write(name, data string) {
	g.t.Helper()
	p := filepath.Join(g.dir, name)
	if err := os.MkdirAll(filepath.Dir(p), 0700); err != nil {
		g.t.Fatal(err)
	}
	if err := os.WriteFile(p, []byte(data), 0700); err != nil {
		g.t.Fatal(err)
	}
}

func (g *gitTxnFixture) check(name, want string) {
	g.t.Helper()
	p := filepath.Join(g.dir, name)
	b, err := os.ReadFile(p)
	if err != nil || string(b) != want {
		g.t.Fatalf("%s: %q %v, want %q", name, b, err, want)
	}
}

func (g *gitTxnFixture) state() [3]string {
	return [3]string{g.git("rev-parse", "HEAD"), g.git("write-tree"), g.git("--no-optional-locks", "status", "--porcelain", "-z", "-uall")}
}

func (g *gitTxnFixture) commit(versions map[string]string, paths ...string) int {
	body := commitRequest{ExpectedTarget: g.target, Versions: versions, StageAll: len(paths) == 0, Message: "exact selection", Paths: paths}
	return postGitFixture(g.t, g.s, g.mobile, g.id, "git/commit", body)
}

func (g *gitTxnFixture) discard(name, version string, untracked bool) int {
	return postGitFixture(g.t, g.s, g.mobile, g.id, "git/discard", discardRequest{ExpectedTarget: g.target, Path: name, Version: version, Untracked: untracked})
}

func TestProjectGitIndexPublicationRecovery(t *testing.T) {
	for _, hash := range []string{"", "abc123"} {
		dir := t.TempDir()
		index := filepath.Join(dir, "index")
		// Force replacement to fail after the reservation was released.
		if err := os.Mkdir(index, 0700); err != nil {
			t.Fatal(err)
		}
		tx := &gitIndexTxn{index: index, lock: index + ".lock", commitHash: hash}
		if err := os.WriteFile(tx.lock, []byte("prepared"), 0600); err != nil {
			t.Fatal(err)
		}
		err := tx.publish()
		if err == nil || gitWriteStatus(err) != 409 {
			t.Fatalf("expected a recoverable conflict, got %v", err)
		}
		body := gitWriteFailure(err)
		action := "discard"
		if hash != "" {
			action = "commit"
		}
		if body["status"] != "partial" || body["operation"] != action || body["commitHash"] != hash ||
			!strings.Contains(body["error"], "请勿重复操作") || strings.Contains(body["error"], dir) {
			t.Fatalf("incorrect result: %v", body)
		}
		data, err := os.ReadFile(filepath.Join(dir, body["recoveryIndex"]))
		if err != nil || string(data) != "prepared" || tx.lock != "" {
			t.Fatalf("missing recovery copy: %q %v", data, err)
		}
		if _, err := os.Stat(index + ".lock"); !os.IsNotExist(err) {
			t.Fatalf("stale lock: %v", err)
		}
	}
}

func TestProjectGitPathOverlap(t *testing.T) {
	runGitTxnClients(t, func(t *testing.T, g *gitTxnFixture) {
		for _, name := range []string{"plain", "staged", "late", "ignored", "index-only"} {
			g.write(name+"/a", "a")
			g.write(name+"/b", "b")
		}
		g.write(".gitignore", "/ignored\n")
		g.git("add", "-f", ".")
		g.git("commit", "-m", "directories")
		for _, name := range []string{"plain", "late", "ignored"} {
			for _, path := range []string{name + "/a", name + "/b", name} {
				if err := os.Remove(filepath.Join(g.dir, path)); err != nil {
					t.Fatal(err)
				}
			}
		}
		g.git("rm", "-r", "staged", "index-only")
		g.write("index-only", "index blocker")
		g.git("add", "index-only")
		if err := os.Remove(filepath.Join(g.dir, "index-only")); err != nil {
			t.Fatal(err)
		}
		for _, name := range []string{"plain", "staged", "ignored"} {
			g.write(name, "draft\x00bytes")
		}
		if err := os.Remove(filepath.Join(g.dir, "main.txt")); err != nil {
			t.Fatal(err)
		}
		g.write("main.txt/new", "child")
		vs := map[string]string{}
		for _, row := range gitSnapshot(t.Context(), g.dir, nil).Files {
			vs[row.Path] = row.Version
		}
		g.write("late", "draft\x00bytes")
		before := g.state()
		for _, name := range []string{"plain/a", "staged/a", "late/a", "ignored/a", "index-only/a", "main.txt"} {
			if vs[name] == "" || g.discard(name, vs[name], false) != 409 {
				t.Fatalf("unsafe discard %s, versions=%v", name, vs)
			}
		}
		for _, name := range []string{"plain", "staged", "main.txt/new"} {
			if vs[name] == "" || g.discard(name, vs[name], true) != 409 {
				t.Fatalf("unsafe untracked discard %s", name)
			}
		}
		for _, name := range []string{"plain", "staged", "plain/a", "main.txt/new", "main.txt"} {
			if vs[name] == "" || g.commit(map[string]string{name: vs[name]}, name) != 409 {
				t.Fatalf("unsafe partial commit %s", name)
			}
		}
		if after := g.state(); after != before {
			t.Fatalf("state changed: %q -> %q", before, after)
		}
		for _, name := range []string{"plain", "staged", "late", "ignored"} {
			g.check(name, "draft\x00bytes")
		}
		g.check("main.txt/new", "child")
		// A complete group can be committed, without touching other groups.
		paths := []string{"staged", "staged/a", "staged/b"}
		full := map[string]string{}
		for _, name := range paths {
			full[name] = vs[name]
		}
		if code := g.commit(full, paths...); code != 200 {
			t.Fatalf("complete group: %d", code)
		}
		if delta := g.git("diff", "--no-renames", "--name-status", before[0], "HEAD"); delta != "A\tstaged\nD\tstaged/a\nD\tstaged/b" ||
			g.git("show", ":index-only") != "index blocker" || g.git("show", ":staged") != "draft\x00bytes" {
			t.Fatalf("unexpected change: %q", delta)
		}
	})
}

func TestProjectGitCommitTransactionInterrupted(t *testing.T) {
	runGitTxnClients(t, func(t *testing.T, g *gitTxnFixture) {
		g.write("main.txt", "old stage")
		g.git("add", "main.txt")
		g.write("main.txt", "other local edit")
		g.write("draft", "first")
		version := gitTestVersion(t, g.dir, "draft")
		before := g.state()

		// The candidate tree stays identical, but the reviewed working copy
		// changes before publication. The final version check must catch this.
		g.write(".git/hooks/pre-commit", "#!/bin/sh\nprintf newer-edit > draft\n")
		if code := g.commit(map[string]string{"draft": version}, "draft"); code != 409 {
			t.Fatalf("commit after concurrent edit: %d", code)
		}
		g.check("draft", "newer-edit")
		if after := g.state(); after != before {
			t.Fatalf("stale commit changed state: %q -> %q", before, after)
		}
		if err := os.Remove(filepath.Join(g.dir, ".git", "hooks", "pre-commit")); err != nil {
			t.Fatal(err)
		}

		// Cancel exactly at the last permission check, without timing a
		// network disconnect against the speed of the local Git executable.
		version = gitTestVersion(t, g.dir, "draft")
		files, err := gitSelection(t.Context(), g.dir, []string{"draft"}, false, map[string]string{"draft": version})
		if err != nil {
			t.Fatal(err)
		}
		ctx, cancel := context.WithCancel(t.Context())
		defer cancel()
		_, err = commitReviewedGitChanges(ctx, g.dir, "cancel", files, func() bool {
			cancel()
			return true
		})
		if ctx.Err() == nil || !errors.Is(err, errGitReview) {
			t.Fatalf("late cancellation not honored: %v", err)
		}
		if after := g.state(); after != before {
			t.Fatalf("cancellation changed state: %q -> %q", before, after)
		}
		g.check("draft", "newer-edit")
		g.check("main.txt", "other local edit")
	})
}

func TestProjectGitCommitTransaction(t *testing.T) {
	runGitTxnClients(t, func(t *testing.T, g *gitTxnFixture) {
		g.write("main.txt", "staged")
		g.git("add", "main.txt")
		g.write("main.txt", "working")
		g.write("draft", "new")
		g.write("other", "keep")
		vs := map[string]string{}
		for _, row := range gitSnapshot(t.Context(), g.dir, nil).Files {
			vs[row.Path] = row.Version
		}
		single := map[string]string{"draft": vs["draft"]}
		before := g.state()
		g.write(".git/index.lock", "busy")
		if g.commit(single, "draft") != 409 || g.discard("draft", vs["draft"], true) != 409 {
			t.Fatal("bypassed external Git writer")
		}
		g.check(".git/index.lock", "busy")
		if err := os.Remove(filepath.Join(g.dir, ".git", "index.lock")); err != nil {
			t.Fatal(err)
		}
		g.git("config", "user.useConfigOnly", "true")
		g.git("config", "--unset", "user.email")
		if g.commit(single, "draft") != 400 || g.commit(vs) != 400 {
			t.Fatal("expected author failure for selected and all")
		}
		if after := g.state(); after != before {
			t.Fatalf("failed author changed state: %q -> %q", before, after)
		}
		g.git("config", "user.email", "tester@example.com")
		g.write(".git/hooks/pre-commit", "#!/bin/sh\ngit add -- other\nexit 1\n")
		if code := g.commit(single, "draft"); code != 400 {
			t.Fatalf("hook rejection: %d", code)
		}
		g.write(".git/hooks/pre-commit", "#!/bin/sh\ngit add -- other\n")
		if code := g.commit(single, "draft"); code != 409 {
			t.Fatalf("hook introduced an unreviewed path: %d", code)
		}
		// No CHERRY_PICK_HEAD between steps. The sequencer alone must
		// protect against both a late change and a second client's retry.
		g.write(".git/hooks/pre-commit", "#!/bin/sh\nmkdir .git/sequencer\n")
		if g.commit(single, "draft") != 409 || g.commit(single, "draft") != 409 {
			t.Fatal("commit ignored a pending Git operation")
		}
		if err := os.Remove(filepath.Join(g.dir, ".git", "sequencer")); err != nil {
			t.Fatal(err)
		}
		if after := g.state(); after != before {
			t.Fatalf("failure changed state: %q -> %q", before, after)
		}
		g.check("draft", "new")
		g.check("main.txt", "working")
		g.check("other", "keep")
		if err := os.Remove(filepath.Join(g.dir, ".git", "hooks", "pre-commit")); err != nil {
			t.Fatal(err)
		}
		if code := g.commit(single, "draft"); code != 200 {
			t.Fatalf("retry: %d", code)
		}
		if g.git("show", ":main.txt") != "staged" || g.git("diff", "--name-only", before[0], "HEAD") != "draft" {
			t.Fatal("unselected paths changed")
		}
		g.check("main.txt", "working")
	})
}
