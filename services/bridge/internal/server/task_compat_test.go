package server

import (
	"context"
	"encoding/json"
	"strings"
	"testing"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/e2ee"
)

func TestSessionIdentityLegacyTaskControl(t *testing.T) {
	s, _, dir, _, _ := newPolicyFixture(t)
	id := s.store.Create("unit", "upgrade", dir, "").ID
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	run := newDetachedRun(id, "", "live", cancel)
	run.provider, run.dir, run.source = "unit", canonicalDir(dir), "desktop"
	s.registerRun(run)
	s.enqueueTurn(id, QueuedTurn{ID: "first", Prompt: "preserve", provider: "unit", dir: run.dir, Source: "desktop"})
	for _, mobile := range []bool{false, true} {
		request := func(method, path string, status int) map[string]any {
			t.Helper()
			got := policyRequest(s, mobile, method, id+path)
			if got.Code != status {
				t.Fatalf("mobile=%v %s expected %d, got %d", mobile, path, status, got.Code)
			}
			body := got.Body.Bytes()
			if mobile {
				var env e2ee.Envelope
				if err := json.Unmarshal(body, &env); err != nil {
					t.Fatal(err)
				}
				raw, err := e2ee.Decrypt(make([]byte, 32), env, []byte("fixture"))
				if err != nil {
					t.Fatal(err)
				}
				body = raw
			}
			var data map[string]any
			if err := json.Unmarshal(body, &data); err != nil {
				t.Fatal(err)
			}
			return data
		}
		d := request("GET", "", 200)
		if d["taskControlVersion"] != float64(2) || d["runId"] != run.runID || d["canCancel"] != true {
			t.Fatalf("missing current capability for mobile=%v", mobile)
		}
		for _, item := range []struct{ method, path, field string }{{"POST", "/cancel", "runId"}, {"DELETE", "/queue", "qid"}, {"POST", "/queue/flush", "qid"}} {
			got := request(item.method, item.path, 409)
			msg, _ := got["error"].(string)
			if got["code"] != "task_control_upgrade_required" || got["requiredField"] != item.field || !strings.Contains(msg, "更新") {
				t.Fatalf("legacy response: %v", got)
			}
		}
		if got := request("POST", "/cancel?runId=stale", 409); got["code"] != nil {
			t.Fatal("stale run is not an old client")
		}
		if len(s.listQueue(id)) != 1 || ctx.Err() != nil {
			t.Fatal("an untargeted operation changed a task")
		}
	}
	if got := policyRequest(s, true, "POST", id+"/cancel?runId="+run.runID); got.Code != 200 || ctx.Err() == nil {
		t.Fatal("explicit cancellation failed")
	}
}
