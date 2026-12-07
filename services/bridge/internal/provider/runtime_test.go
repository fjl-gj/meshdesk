package provider

import (
	"archive/zip"
	"os"
	"path/filepath"
	"testing"
)

func TestNodeArchiveSpecCrossPlatform(t *testing.T) {
	cases := []struct {
		goos, goarch string
		wantPlat     string
		wantExt      string
	}{
		{"windows", "amd64", "win-x64", "zip"},
		{"windows", "arm64", "win-arm64", "zip"},
		{"darwin", "arm64", "darwin-arm64", "tar.gz"},
		{"darwin", "amd64", "darwin-x64", "tar.gz"},
		{"linux", "amd64", "linux-x64", "tar.gz"},
		{"linux", "arm64", "linux-arm64", "tar.gz"},
	}
	for _, tc := range cases {
		p, e, err := nodeArchiveSpec(tc.goos, tc.goarch)
		if err != nil || p != tc.wantPlat || e != tc.wantExt {
			t.Fatalf("%s/%s => (%q,%q,%v), want (%q,%q,nil)", tc.goos, tc.goarch, p, e, err, tc.wantPlat, tc.wantExt)
		}
	}
}

func TestSafeZipExtractAndTraversalBlock(t *testing.T) {
	tmp := t.TempDir()
	goodZip := filepath.Join(tmp, "good.zip")
	f, err := os.Create(goodZip)
	if err != nil {
		t.Fatal(err)
	}
	zw := zip.NewWriter(f)
	w, _ := zw.Create("node-v22.0.0-win-x64/node.exe")
	_, _ = w.Write([]byte("fake-bin"))
	_ = zw.Close()
	_ = f.Close()

	dest := filepath.Join(tmp, "out")
	if err := extractZipStripTop(goodZip, dest, true); err != nil {
		t.Fatalf("extract good zip failed: %v", err)
	}
	if _, err := os.Stat(filepath.Join(dest, "node.exe")); err != nil {
		t.Fatalf("expected stripped node.exe in dest: %v", err)
	}

	if _, err := safeJoinDest(dest, "../../evil.exe"); err == nil {
		t.Fatalf("expected zip-slip traversal error")
	}
}

func TestCleanVersionOutputSkipsCodexArg0Warning(t *testing.T) {
	stderr := "WARNING: failed to clean up stale arg0 temp dirs: 目录不是空的。 (os error 145)\n"
	stdout := "codex-cli 0.174.0-alpha.17\n"
	if got := cleanVersionOutput(stdout, stderr); got != "codex-cli 0.174.0-alpha.17" {
		t.Fatalf("got %q, want codex-cli 0.174.0-alpha.17", got)
	}
	if got := cleanVersionOutput("", stderr+"codex-cli 0.174.0\n"); got != "codex-cli 0.174.0" {
		t.Fatalf("stderr fallback failed: got %q", got)
	}
}
