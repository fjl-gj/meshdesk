package provider

import (
	"fmt"
	"testing"
)

func TestCodexSemverComparison(t *testing.T) {
	if !isNewerCodexVersion("codex-cli 0.173.0-alpha.4.1", "codex-cli 0.155.1") {
		t.Fatal("expected 0.173.0-alpha.4.1 > 0.155.1")
	}
	if isNewerCodexVersion("codex-cli 0.155.1", "codex-cli 0.173.0-alpha.4.1") {
		t.Fatal("expected 0.155.1 not newer than 0.173.0-alpha.4.1")
	}
	if !isNewerCodexVersion("codex-cli 0.173.0", "codex-cli 0.173.0-alpha.4.1") {
		t.Fatal("expected stable 0.173.0 > prerelease 0.173.0-alpha.4.1")
	}
	if normalizeEffort("ultra") != "ultra" {
		t.Fatalf("expected ultra effort preserved, got %q", normalizeEffort("ultra"))
	}
	err := fmt.Errorf(`{"error":{"code":"model_not_found","subreason":"model_not_in_accessible_catalog"}}`)
	if !isCodexModelUnsupportedErr(err) {
		t.Fatal("expected model_not_found to match unsupported model helper")
	}
}
