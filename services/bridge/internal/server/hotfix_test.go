package server

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
	"unicode/utf8"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/e2ee"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
)

func TestUploadAttachmentFallsBackSafelyForOutsideWorkdir(t *testing.T) {
	allowed := t.TempDir()
	outside := t.TempDir()
	s := &Server{allowedDirs: []string{allowed}}

	key := bytes.Repeat([]byte{0x42}, 32)
	aad := []byte("POST|/api/v1/sessions/s1/upload|1|n")
	plain, _ := json.Marshal(map[string]string{
		"fileName": "test.png",
		"dataB64":  base64.StdEncoding.EncodeToString([]byte("pngbytes")),
		"workdir":  outside,
	})
	env, err := e2ee.Encrypt(key, plain, aad)
	if err != nil {
		t.Fatal(err)
	}
	raw, _ := json.Marshal(env)

	req := httptest.NewRequest(http.MethodPost, "/api/v1/sessions/s1/upload", bytes.NewReader(raw))
	ctx := context.WithValue(req.Context(), ctxSharedKey, key)
	ctx = context.WithValue(ctx, ctxReqAAD, aad)
	rec := httptest.NewRecorder()
	s.handleUploadAttachment(rec, req.WithContext(ctx))

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 safe fallback for outside workdir, got %d body=%s", rec.Code, rec.Body.String())
	}
	var respEnv e2ee.Envelope
	if err := json.Unmarshal(rec.Body.Bytes(), &respEnv); err != nil {
		t.Fatalf("unmarshal response envelope: %v", err)
	}
	respPlain, err := e2ee.Decrypt(key, respEnv, aad)
	if err != nil {
		t.Fatalf("decrypt response: %v", err)
	}
	var resp map[string]any
	if err := json.Unmarshal(respPlain, &resp); err != nil {
		t.Fatalf("unmarshal response payload: %v", err)
	}
	savedPath, _ := resp["path"].(string)
	wantPrefix := filepath.Join(allowed, ".meshdesk_uploads") + string(filepath.Separator)
	if !strings.HasPrefix(savedPath, wantPrefix) {
		t.Fatalf("expected saved path under %q, got %q", wantPrefix, savedPath)
	}
	if _, err := os.Stat(savedPath); err != nil {
		t.Fatalf("expected uploaded file to exist at %q: %v", savedPath, err)
	}
	if entries, err := os.ReadDir(outside); err != nil || len(entries) != 0 {
		t.Fatalf("outside dir must remain untouched, got entries=%d err=%v", len(entries), err)
	}
}

func TestApprovalCommandTruncatesUTF8Safely(t *testing.T) {
	s := &Server{approvalHub: newApprovalBroker(), events: newEventBus()}
	longCJK := strings.Repeat("删除生产数据", 80) // 480 runes
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	done := make(chan struct{})
	go func() {
		defer close(done)
		_, _ = s.requestApproval(ctx, provider.ApprovalPrompt{
			SessionID: "s_utf8",
			Title:     "Test",
			Reason:    "risk",
			Command:   longCJK,
		})
	}()

	var items []PendingApproval
	for i := 0; i < 40; i++ {
		items = s.listPendingApprovals()
		if len(items) > 0 {
			break
		}
		time.Sleep(10 * time.Millisecond)
	}
	cancel()
	<-done

	if len(items) == 0 {
		t.Fatalf("expected pending approval item")
	}
	if !utf8.ValidString(items[0].Command) {
		t.Fatalf("truncated command is invalid UTF-8: %q", items[0].Command)
	}
	if len([]rune(items[0].Command)) > 323 {
		t.Fatalf("expected <= 323 runes, got %d", len([]rune(items[0].Command)))
	}
}
