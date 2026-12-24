package provider

import (
	"context"
	"encoding/json"
	"sync"
	"testing"
)

func TestProjectProviderIsolation(t *testing.T) {
	var turns sync.Map
	release, err := reserveNativeTurn(&turns, "same", "readonly")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := reserveNativeTurn(&turns, "same", ""); err == nil {
		t.Fatal("active subscriber replaced")
	}
	if mode, _ := turns.Load("same"); mode != "readonly" {
		t.Fatal("permission changed")
	}
	release()
	if release, err = reserveNativeTurn(&turns, "same", ""); err != nil {
		t.Fatal(err)
	}
	release()
	agy := &agyACPClient{loaded: map[string]*agyLoadedSession{"same": {cwd: "team-a/project"}}}
	if _, err := agy.resumeSingleFlight(context.Background(), "same", "team-b/project", nil); err == nil {
		t.Fatal("reused session from another project")
	}
	var seen string
	c := &codexAppServerClient{subs: map[string]func(string, json.RawMessage){
		"a": func(string, json.RawMessage) { seen += "a" },
		"b": func(string, json.RawMessage) { seen += "b" },
	}}
	for _, params := range []string{`{"delta":"orphan"}`, `{"threadId":"c"}`, `{"threadId":"b"}`, `{"thread":{"id":"a"}}`} {
		c.routeThreadEvent("item/agentMessage/delta", json.RawMessage(params))
	}
	if seen != "ba" {
		t.Fatal("incorrect thread routing", seen)
	}
}
