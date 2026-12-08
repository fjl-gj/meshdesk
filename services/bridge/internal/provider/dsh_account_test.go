package provider

import (
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestSyncDshWebAccountToACP(t *testing.T) {
	tmp := t.TempDir()
	webPath := filepath.Join(tmp, ".dsh", "profiles", "web", "cordis.patch.yml")
	acpPath := filepath.Join(tmp, ".dsh", "profiles", "acp", "cordis.patch.yml")

	// 1. No web profile yet -> no-op
	if syncDshWebAccountToACP(tmp, false) {
		t.Fatalf("expected false when web profile missing")
	}

	// 2. Web profile with deepseek-account -> creates managed acp patch
	if err := os.MkdirAll(filepath.Dir(webPath), 0o755); err != nil {
		t.Fatal(err)
	}
	webCfg := "- id: web\n  config:\n    provider: deepseek-account\n    model: deepseek-v4-pro\n"
	if err := os.WriteFile(webPath, []byte(webCfg), 0o600); err != nil {
		t.Fatal(err)
	}
	if !syncDshWebAccountToACP(tmp, false) {
		t.Fatalf("expected true when creating acp patch from web login")
	}
	raw, err := os.ReadFile(acpPath)
	if err != nil {
		t.Fatal(err)
	}
	got := string(raw)
	if !strings.Contains(got, "provider: deepseek-account") || !strings.Contains(got, "model: deepseek-v4-pro") {
		t.Fatalf("unexpected acp patch content:\n%s", got)
	}

	// 3. Idempotent second call returns false
	if syncDshWebAccountToACP(tmp, false) {
		t.Fatalf("expected false on unchanged second sync")
	}

	// 4. Env DEEPSEEK_API_KEY overrides auto-sync
	if syncDshWebAccountToACP(tmp, true) {
		t.Fatalf("expected false when DEEPSEEK_API_KEY env is set")
	}

	// 5. User-customized acp patch without managed header is preserved
	custom := "- id: acp\n  config:\n    provider: deepseek-official\n"
	if err := os.WriteFile(acpPath, []byte(custom), 0o600); err != nil {
		t.Fatal(err)
	}
	if syncDshWebAccountToACP(tmp, false) {
		t.Fatalf("must not overwrite user-customized acp patch")
	}
}

func TestFormatDshError(t *testing.T) {
	raw := errors.New(`no API key for provider route "deepseek-official"`)
	got := formatDshError(raw)
	if !strings.Contains(got.Error(), "dsh --profile web") {
		t.Fatalf("expected login guidance, got: %s", got.Error())
	}
	other := errors.New("network timeout")
	if formatDshError(other) != other {
		t.Fatalf("non-auth error should pass through unchanged")
	}
}
