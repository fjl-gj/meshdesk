package server

import (
	"os"
	"path/filepath"
	"testing"
)

func TestProjectGitCommitTransactionSelectionTree(t *testing.T) {
	// A reviewed removal of a plain file must not implicitly select anything
	// under a directory that takes its place, even after the preview.
	for _, tc := range []struct {
		name         string
		ignore       string
		embedded     bool
		afterPreview bool
		plainChild   bool
		selectChild  bool
	}{
		{name: "hidden-gitlink", ignore: "all", embedded: true},
		{name: "visible-gitlink", ignore: "none", embedded: true},
		{name: "reviewed-sibling", ignore: "all", embedded: true, plainChild: true, selectChild: true},
		{name: "extra-sibling", ignore: "all", embedded: true, plainChild: true},
		{name: "late-gitlink", ignore: "all", embedded: true, afterPreview: true},
		{name: "complete-replacement", ignore: "all", plainChild: true, selectChild: true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			runGitTxnClients(t, func(t *testing.T, g *gitTxnFixture) {
				const parent = "main.txt"
				const child = parent + "/user.txt"
				const link = parent + "/library"
				g.git("config", "diff.ignoreSubmodules", tc.ignore)
				if err := os.Remove(filepath.Join(g.dir, parent)); err != nil {
					t.Fatal(err)
				}
				embed := func() {
					g.write(link+"/file", "subproject")
					g.git("-C", link, "init")
					g.git("-C", link, "add", ".")
					g.git("-C", link, "-c", "user.name=Tester", "-c", "user.email=test@example.com", "commit", "-m", "subproject")
				}
				if tc.embedded && !tc.afterPreview {
					embed()
				}
				if tc.plainChild {
					g.write(child, "ordinary")
				}
				paths := []string{parent}
				if tc.selectChild {
					paths = append(paths, child)
				}
				versions := map[string]string{}
				for _, path := range paths {
					versions[path] = gitTestVersion(t, g.dir, path)
				}
				if tc.afterPreview {
					embed()
				}
				before := g.state()
				code := g.commit(versions, paths...)
				after := g.state()
				if tc.plainChild {
					g.check(child, "ordinary")
				}
				if tc.embedded {
					g.check(link+"/file", "subproject")
					if code != 409 || before != after {
						t.Fatalf("unreviewed subproject: HTTP %d, HEAD/index/worktree %q -> %q", code, before, after)
					}
					return
				}
				delta := g.git("diff", "--ignore-submodules=none", "--no-renames", "--name-status", before[0], "HEAD")
				if code != 200 || delta != "D\tmain.txt\nA\tmain.txt/user.txt" || after[2] != "" {
					t.Fatalf("reviewed replacement: HTTP %d, delta %q, status %q", code, delta, after[2])
				}
			})
		})
	}
}

func TestProjectGitCommitTransactionInitialSelection(t *testing.T) {
	runGitTxnClients(t, func(t *testing.T, g *gitTxnFixture) {
		g.git("symbolic-ref", "HEAD", "refs/heads/unborn")
		g.git("read-tree", "--empty")
		g.write("first", "reviewed")
		version := gitTestVersion(t, g.dir, "first")
		if code := g.commit(map[string]string{"first": version}, "first"); code != 200 {
			t.Fatalf("initial commit: HTTP %d", code)
		}
		if g.git("ls-tree", "-r", "--name-only", "HEAD") != "first" || g.git("ls-files") != "first" {
			t.Fatal("initial commit or index included an unreviewed path")
		}
		g.check("main.txt", "v1\n")
	})
}
