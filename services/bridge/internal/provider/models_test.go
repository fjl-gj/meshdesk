package provider

import "testing"

func TestGroupAntigravityModelsAndResolve(t *testing.T) {
	raw := []ModelOption{
		{ID: "gemini-4-neon-high", Name: "Gemini 4 Neon (High)"},
		{ID: "gemini-4-neon-low", Name: "Gemini 4 Neon (Low)"},
		{ID: "gemini-4-neon-medium", Name: "Gemini 4 Neon (Medium)"},
		{ID: "gemini-4-neon-xhigh", Name: "Gemini 4 Neon (XHigh)"},
		{ID: "gemini-pro-orchestrator", Name: "Orchestrator (Carbon)"},
	}
	grouped, rawSet := groupAntigravityModels(raw)
	if len(grouped) != 2 {
		t.Fatalf("expected 2 base models, got %d", len(grouped))
	}
	if grouped[0].ID != "gemini-4-neon" || grouped[0].Name != "Gemini 4 Neon" {
		t.Fatalf("unexpected base model: %+v", grouped[0])
	}
	if len(grouped[0].ReasoningLevels) != 4 || grouped[0].DefaultReasoning != "medium" {
		t.Fatalf("unexpected reasoning levels: %+v", grouped[0])
	}

	modelCacheMu.Lock()
	agyRawIDSet = rawSet
	modelCacheMu.Unlock()

	mID, eff := resolveAntigravityModelAndEffort("gemini-4-neon", "high")
	if mID != "gemini-4-neon-high" || eff != "high" {
		t.Fatalf("expected gemini-4-neon-high/high, got %s/%s", mID, eff)
	}
	mID2, _ := resolveAntigravityModelAndEffort("MODEL_PLACEHOLDER_M26", "medium")
	if mID2 != "" {
		t.Fatalf("expected placeholder model to be stripped, got %s", mID2)
	}
}
