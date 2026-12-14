package provider

import (
	"context"
	"os"
	"path/filepath"
	"testing"
)

type stubPrefProvider struct{ id string }

func (s *stubPrefProvider) ID() string { return s.id }
func (s *stubPrefProvider) Info() ProviderInfo {
	return ProviderInfo{
		ID:        s.id,
		Name:      "Stub " + s.id,
		Available: true,
		Models:    []ModelOption{{ID: "m-base", Name: "Base"}},
	}
}
func (s *stubPrefProvider) RunTurn(context.Context, TurnRequest, func(StreamEvent)) (TurnResult, error) {
	return TurnResult{}, nil
}

func TestProviderPrefsPersistenceAndRegistryFiltering(t *testing.T) {
	tmp := t.TempDir()
	SetProviderPrefsPath(filepath.Join(tmp, "provider-prefs.json"))
	t.Cleanup(func() { SetProviderPrefsPath("") })

	// Non-existent binaryPath must fail cleanly
	if _, err := SaveProviderPref("codex", ProviderPref{BinaryPath: filepath.Join(tmp, "missing.exe")}); err == nil {
		t.Fatalf("expected error for missing binaryPath")
	}

	fakeBin := filepath.Join(tmp, "fake-cli.cmd")
	if err := os.WriteFile(fakeBin, []byte("@echo off\r\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	saved, err := SaveProviderPref("codex", ProviderPref{
		Disabled:     true,
		BinaryPath:   fakeBin,
		CustomModels: []string{"m-base", " o4-mini ", "o4-mini", "gpt-5.4"},
		DefaultModel: "o4-mini",
	})
	if err != nil {
		t.Fatalf("SaveProviderPref failed: %v", err)
	}
	if len(saved.CustomModels) != 3 || saved.DefaultModel != "o4-mini" {
		t.Fatalf("unexpected saved pref: %+v", saved)
	}

	reg := NewRegistry(&stubPrefProvider{id: "codex"}, &stubPrefProvider{id: "claude"})
	all := reg.ListInfo()
	if len(all) != 2 {
		t.Fatalf("expected 2 total providers, got %d", len(all))
	}
	enabled := reg.ListEnabledInfo()
	if len(enabled) != 1 || enabled[0].ID != "claude" {
		t.Fatalf("expected only claude enabled, got %+v", enabled)
	}
	var codexInfo ProviderInfo
	for _, item := range all {
		if item.ID == "codex" {
			codexInfo = item
		}
	}
	if !codexInfo.Disabled || codexInfo.BinaryPath != fakeBin || len(codexInfo.Models) != 3 {
		t.Fatalf("expected merged pref on codex, got %+v", codexInfo)
	}
}
