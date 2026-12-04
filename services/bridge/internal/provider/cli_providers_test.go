package provider

import (
	"encoding/json"
	"testing"
)

func TestParseDshACPConfigOptionsAndModelMapping(t *testing.T) {
	raw := json.RawMessage(`{
		"configOptions": [
			{
				"id": "model",
				"category": "model",
				"currentValue": "[\"deepseek-official\",\"deepseek-v4-flash\"]",
				"options": [
					{
						"group": "deepseek-official",
						"name": "DeepSeek",
						"options": [
							{"value": "[\"deepseek-official\",\"deepseek-v4-flash\"]", "name": "deepseek-v4-flash"},
							{"value": "[\"deepseek-official\",\"deepseek-flash\"]", "name": "DeepSeek-V4.1-Flash"},
							{"value": "[\"deepseek-official\",\"deepseek-v4-pro\"]", "name": "DeepSeek-V4-Pro"}
						]
					}
				]
			},
			{
				"id": "reasoning_effort",
				"category": "thought_level",
				"currentValue": "high",
				"options": [
					{"value": "off", "name": "Off"},
					{"value": "low", "name": "Low"},
					{"value": "high", "name": "High"},
					{"value": "max", "name": "Max"}
				]
			}
		]
	}`)

	model, effort, mmap := parseACPConfigState(raw)
	if model != `["deepseek-official","deepseek-v4-flash"]` {
		t.Fatalf("unexpected current model: %q", model)
	}
	if effort != "high" {
		t.Fatalf("unexpected current effort: %q", effort)
	}
	st := &agyLoadedSession{model: model, effort: effort, modelValueMap: mmap}
	if got := resolveACPModelValue(st, "deepseek-v4-pro"); got != `["deepseek-official","deepseek-v4-pro"]` {
		t.Fatalf("expected tuple mapping for deepseek-v4-pro, got %q", got)
	}
	if got := resolveACPModelValue(st, "DeepSeek-V4.1-Flash"); got != `["deepseek-official","deepseek-flash"]` {
		t.Fatalf("expected display-name mapping, got %q", got)
	}
	if normalizeDshEffort("off") != "off" || normalizeDshEffort("xhigh") != "max" {
		t.Fatalf("unexpected normalizeDshEffort behavior")
	}
}
