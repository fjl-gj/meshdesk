package provider

import "testing"

func TestParseElectronUpdaterFeed(t *testing.T) {
	sample := `# dsh-feed-origin: stable
version: 0.2.2-rc.5
files:
  - url: >-
      https://download.deepseek.com/dsh-desk/bin/win-x64/stable/deepseek-harness-0.2.2-rc.5-win-x64.exe
    size: 299594368
    sha512: >-
      fuoQRNZstCSpgmXpmrUrEtx4+dQ0VJg0zkBtMBFqP8E772upeG6Wx3aR+3D2mD57QGCqa+S7u8h5l1x1l6SxIg==
path: >-
  https://download.deepseek.com/dsh-desk/bin/win-x64/stable/deepseek-harness-0.2.2-rc.5-win-x64.exe
`
	meta, err := parseElectronUpdaterFeed(sample, "https://download.deepseek.com/dsh-desk/feeds/win-x64/stable.yml")
	if err != nil {
		t.Fatalf("parseElectronUpdaterFeed error: %v", err)
	}
	if meta.Version != "0.2.2-rc.5" {
		t.Fatalf("version = %q", meta.Version)
	}
	wantURL := "https://download.deepseek.com/dsh-desk/bin/win-x64/stable/deepseek-harness-0.2.2-rc.5-win-x64.exe"
	if meta.URL != wantURL {
		t.Fatalf("url = %q, want %q", meta.URL, wantURL)
	}
	wantSHA := "fuoQRNZstCSpgmXpmrUrEtx4+dQ0VJg0zkBtMBFqP8E772upeG6Wx3aR+3D2mD57QGCqa+S7u8h5l1x1l6SxIg=="
	if meta.SHA512 != wantSHA {
		t.Fatalf("sha512 = %q, want %q", meta.SHA512, wantSHA)
	}
}
