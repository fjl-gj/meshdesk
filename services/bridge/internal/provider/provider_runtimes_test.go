package provider

import (
	"os"
	"path/filepath"
	"testing"
)

func TestSelectActiveRuntimeAndOriginRouting(t *testing.T) {
	tmp := t.TempDir()
	deskBin := filepath.Join(tmp, "codex-desktop.exe")
	cliBin := filepath.Join(tmp, "codex-cli.cmd")
	if err := os.WriteFile(deskBin, []byte("stub"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(cliBin, []byte("stub"), 0o600); err != nil {
		t.Fatal(err)
	}
	desk := RuntimeInfo{Available: true, BinaryPath: deskBin, Version: "0.180.0"}
	cli := RuntimeInfo{Available: true, BinaryPath: cliBin, Version: "0.177.4"}

	// OriginForm overrides preferredRuntime when resuming a session.
	bin, _, chosen := selectActiveRuntime("codex", "cli", "desktop", desk, cli)
	if bin != cliBin || chosen != "cli" {
		t.Fatalf("expected cli runtime for cli origin, got bin=%s chosen=%s", bin, chosen)
	}
	bin, _, chosen = selectActiveRuntime("codex", "desktop", "cli", desk, cli)
	if bin != deskBin || chosen != "desktop" {
		t.Fatalf("expected desktop runtime for desktop origin, got bin=%s chosen=%s", bin, chosen)
	}

	// New session honors preferredRuntime; auto chooses newer semver.
	bin, _, chosen = selectActiveRuntime("codex", "", "cli", desk, cli)
	if bin != cliBin || chosen != "cli" {
		t.Fatalf("expected preferred cli runtime, got bin=%s chosen=%s", bin, chosen)
	}
	bin, _, chosen = selectActiveRuntime("codex", "", "", desk, cli)
	if bin != deskBin || chosen != "desktop" {
		t.Fatalf("expected auto to pick newer desktop runtime, got bin=%s chosen=%s", bin, chosen)
	}

	// GUI-only desktop shells (e.g. Antigravity.exe) are never executed directly as CLI.
	agyGui := RuntimeInfo{Available: true, BinaryPath: deskBin, Version: "1.5.30"}
	agyCli := RuntimeInfo{Available: true, BinaryPath: cliBin, Version: "1.5.30"}
	bin, _, chosen = selectActiveRuntime("antigravity", "desktop", "desktop", agyGui, agyCli)
	if bin != cliBin || chosen != "cli" {
		t.Fatalf("expected antigravity to execute agy cli binary, got bin=%s chosen=%s", bin, chosen)
	}
}

func TestResolveAntigravityAppDataDir(t *testing.T) {
	cases := []struct {
		origin, pref, want string
	}{
		{"desktop", "cli", "antigravity"},
		{"cli", "desktop", "antigravity-cli"},
		{"", "cli", "antigravity-cli"},
		{"", "desktop", "antigravity"},
		{"", "", "antigravity"},
	}
	for _, tc := range cases {
		if got := resolveAntigravityAppDataDir(tc.origin, tc.pref); got != tc.want {
			t.Fatalf("origin=%q pref=%q: want %q, got %q", tc.origin, tc.pref, tc.want, got)
		}
	}
}

func TestSaveProviderPrefDualRuntimeFields(t *testing.T) {
	tmp := t.TempDir()
	SetProviderPrefsPath(filepath.Join(tmp, "prefs.json"))
	t.Cleanup(func() { SetProviderPrefsPath("") })

	deskBin := filepath.Join(tmp, "codex.exe")
	cliBin := filepath.Join(tmp, "codex.cmd")
	_ = os.WriteFile(deskBin, []byte("x"), 0o600)
	_ = os.WriteFile(cliBin, []byte("x"), 0o600)

	saved, err := SaveProviderPref("codex", ProviderPref{
		PreferredRuntime:  "desktop",
		DesktopBinaryPath: deskBin,
		CLIBinaryPath:     cliBin,
	})
	if err != nil {
		t.Fatalf("SaveProviderPref failed: %v", err)
	}
	if saved.PreferredRuntime != "desktop" || saved.DesktopBinaryPath != deskBin || saved.CLIBinaryPath != cliBin {
		t.Fatalf("unexpected saved pref: %+v", saved)
	}
	// Reload from disk
	SetProviderPrefsPath(filepath.Join(tmp, "prefs.json"))
	got := GetProviderPref("codex")
	if got.PreferredRuntime != "desktop" || got.DesktopBinaryPath != deskBin || got.CLIBinaryPath != cliBin {
		t.Fatalf("reloaded pref mismatch: %+v", got)
	}
}
