package server

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/discovery"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/e2ee"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/store"
)

func TestMobileListsOlderCodexProjects(t *testing.T) {
	dir := t.TempDir()
	st, err := store.NewSessionStore(filepath.Join(dir, "sessions.json"))
	if err != nil {
		t.Fatal(err)
	}
	const count = 145
	for i := 0; i < count; i++ {
		project := "recent"
		if i == 0 {
			project = "old-project"
		}
		path := filepath.Join(dir, fmt.Sprintf("rollout-%d.jsonl", i))
		raw := fmt.Sprintf(`{"type":"session_meta","payload":{"id":"s%d","cwd":"/repo/%s","source":"vscode"}}
{"type":"response_item","payload":{"type":"message","role":"user","content":[{"text":"task %d"}]}}
`, i, project, i)
		if err := os.WriteFile(path, []byte(raw), 0600); err != nil {
			t.Fatal(err)
		}
		ts := time.Unix(1700000000+int64(i), 0)
		if err := os.Chtimes(path, ts, ts); err != nil {
			t.Fatal(err)
		}
	}
	srv := &Server{store: st, codexIdx: discovery.NewCodexIndex(dir)}
	key, aad := make([]byte, 32), []byte("phone|1|GET|/api/v1/sessions")
	req := httptest.NewRequest(http.MethodGet, "/api/v1/sessions", nil)
	ctx := context.WithValue(req.Context(), ctxSharedKey, key)
	req = req.WithContext(context.WithValue(ctx, ctxReqAAD, aad))
	for _, stage := range []string{"scan", "cache"} {
		rec := httptest.NewRecorder()
		srv.handleListSessions(rec, req)
		var env e2ee.Envelope
		if err := json.Unmarshal(rec.Body.Bytes(), &env); err != nil {
			t.Fatal(err)
		}
		plain, err := e2ee.Decrypt(key, env, aad)
		if err != nil {
			t.Fatal(err)
		}
		var got struct{ Sessions []discovery.SessionSummary }
		if err := json.Unmarshal(plain, &got); err != nil {
			t.Fatal(err)
		}
		if len(got.Sessions) != count || got.Sessions[count-1].ProjectName != "old-project" {
			t.Fatalf("%s returned %d sessions, want all %d including old project", stage, len(got.Sessions), count)
		}
	}
	// A link from the phone cache must still open after a bridge restart, before any list request.
	srv.codexIdx = discovery.NewCodexIndex(dir)
	det, ok := srv.loadAnySession("cdx_s0")
	if !ok || len(det.Messages) != 1 || det.Messages[0].Content != "task 0" {
		t.Fatal("old session not readable on cold start")
	}
}
