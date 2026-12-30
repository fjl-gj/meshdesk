package server

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http/httptest"
	"testing"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/e2ee"
)

func TestDeliveryTraceMatchesPhoneAndRelay(t *testing.T) {
	s, p, dir, _, _ := newPolicyFixture(t)
	id := s.store.Create("unit", "fixture", dir, "").ID
	for _, tc := range []struct{ target, stage string }{{"missing", "rejected"}, {id, "accepted"}} {
		key, aad := make([]byte, 32), []byte("fixture")
		env, err := e2ee.Encrypt(key, []byte(`{"prompt":"private task"}`), aad)
		if err != nil {
			t.Fatal(err)
		}
		body, _ := json.Marshal(env)
		r := httptest.NewRequest("POST", "/api/v1/sessions/"+tc.target+"/messages", bytes.NewReader(body))
		ctx := context.WithValue(r.Context(), ctxSharedKey, key)
		ctx = context.WithValue(ctx, ctxReqAAD, aad)
		r.Header.Set("X-MeshDesk-Nonce", "0123456789abcdef01234567")
		if tc.target == id {
			p.release <- struct{}{}
		}
		w := httptest.NewRecorder()
		s.mux.ServeHTTP(w, r.WithContext(ctx))
		var stages []string
		for _, l := range snapshotDiagLogs() {
			if l.Trace != "8865fea8edb6" {
				continue
			}
			if l.SessionID != "" || l.Error != "" || l.Model != "" || l.Provider != "" || l.OK == (l.Action == "bridge.rejected") {
				t.Fatalf("unsafe delivery diagnostics: %+v", l)
			}
			stages = append(stages, l.Action)
		}
		if len(stages) < 2 || stages[len(stages)-2] != "bridge.received" || stages[len(stages)-1] != "bridge."+tc.stage {
			t.Fatalf("unexpected trace HTTP %d: %v", w.Code, stages)
		}
	}
	waitRunEnd(t, s, id)
}
