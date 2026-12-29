package provider

import (
	"context"
	"encoding/json"
	"strings"
	"sync"
	"testing"
	"time"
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

type approvalSink chan string

func (w approvalSink) Write(p []byte) (int, error) { w <- string(p); return len(p), nil }
func (w approvalSink) Close() error                { return nil }

func TestACPApprovalCannotCrossDataRootOrSuccessor(t *testing.T) {
	request := acpRPCMsg{Method: "session/request_permission", ID: json.RawMessage("1"), Params: json.RawMessage(`{"sessionId":"same","toolCall":{"title":"git push --force"},"options":[{"optionId":"yes","kind":"allow_once"},{"optionId":"no","kind":"reject_once"}]}`)}
	for _, scenario := range []string{"own", "late", "readonly"} {
		t.Run(scenario, func(t *testing.T) {
			out := make(approvalSink, 1)
			client := &agyACPClient{providerID: "antigravity", stdin: out}
			ctx, cancel := context.WithCancel(context.Background())
			defer cancel()
			entered := make(chan struct{})
			complete := make(chan struct{})
			owner := &acpApprovalTurn{ctx: ctx, readOnly: scenario == "readonly", approve: func(context.Context, ApprovalPrompt) (bool, error) { close(entered); <-complete; return true, nil }}
			release, err := reserveNativeTurn(&client.nativeTurns, "same", owner)
			if err != nil {
				t.Fatal(err)
			}
			defer release()
			client.handleServerRequest(request)
			if scenario != "readonly" {
				select {
				case <-entered:
				case <-time.After(time.Second):
					t.Fatal("turn handler not called")
				}
			}
			if scenario == "late" {
				release()
				if _, err := reserveNativeTurn(&client.nativeTurns, "same", &acpApprovalTurn{ctx: ctx}); err != nil {
					t.Fatal(err)
				}
			}
			close(complete)
			select {
			case reply := <-out:
				if strings.Contains(reply, `"optionId":"yes"`) != (scenario == "own") {
					t.Fatal(reply)
				}
			case <-time.After(time.Second):
				t.Fatal("approval response missing")
			}
		})
	}
}
