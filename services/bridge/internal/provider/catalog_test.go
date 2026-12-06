package provider

import "testing"

func TestNormalizeSemverAndCompare(t *testing.T) {
	if got := NormalizeSemver("codex-cli 0.173.0-alpha.4"); got != "0.173.0-alpha.4" {
		t.Fatalf("unexpected semver: %q", got)
	}
	if got := NormalizeSemver("2.1.12 (Claude Code)"); got != "2.1.12" {
		t.Fatalf("unexpected claude semver: %q", got)
	}
	if !IsNewerVersion("0.174.0", "0.173.0") {
		t.Fatal("expected 0.174.0 > 0.173.0")
	}
	if !IsNewerVersion("0.173.0", "0.173.0-alpha.4") {
		t.Fatal("expected stable > prerelease")
	}
	if IsNewerVersion("0.173.0", "0.173.0") {
		t.Fatal("equal versions should not be newer")
	}
}

func TestBuiltinInstallSpecs(t *testing.T) {
	for _, id := range []string{"codex", "claude", "opencode", "antigravity", "dsh", "workbuddy"} {
		spec, ok := LookupInstallSpec(id)
		if !ok || spec.Homepage == "" {
			t.Fatalf("missing install spec for %s", id)
		}
	}
	if _, ok := LookupInstallSpec("unknown-agent"); ok {
		t.Fatal("unexpected spec for unknown agent")
	}
}
