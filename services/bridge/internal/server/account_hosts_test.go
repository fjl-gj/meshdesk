package server

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/security"
)

func TestDesktopDirectoryBinding(t *testing.T) {
	dir := t.TempDir()
	auth, err := security.NewAuthManager(filepath.Join(dir, "auth"))
	if err != nil {
		t.Fatal(err)
	}
	var calls []string
	mock := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/account-api/hosts" || r.Header.Get("Authorization") != "Bearer test-session" {
			t.Error("unexpected directory request")
			http.Error(w, "bad", 400)
			return
		}
		var body map[string]string
		if json.NewDecoder(r.Body).Decode(&body) != nil || body["id"] != auth.PublicKeyB64() {
			t.Error("must derive identity locally")
		}
		if r.Method == "POST" && (body["name"] != "Work" || len(body) != 2) {
			t.Error("only ID and display name may be shared")
		}
		if r.Method == "DELETE" && len(body) != 1 {
			t.Error("only ID needed")
		}
		calls = append(calls, r.Method)
		writePlainJSON(w, 200, map[string]any{"ok": true})
	}))
	defer mock.Close()
	s := New("Work", nil, "test", auth, nil, nil)
	s.launchCfgPath = filepath.Join(dir, "config")
	if err := s.saveAccountSession(localAccountSession{APIBase: mock.URL, SessionToken: "test-session"}); err != nil {
		t.Fatal(err)
	}
	for _, path := range []string{"bind-host", "unbind-host"} {
		rec := httptest.NewRecorder()
		s.handleLocalAccountRoute(rec, httptest.NewRequest("POST", "/local/account/"+path, strings.NewReader(`{"id":"other"}`)))
		if rec.Code != 200 || strings.Contains(rec.Body.String(), "test-session") {
			t.Fatal("directory request failed or leaked credentials")
		}
	}
	if strings.Join(calls, ",") != "POST,DELETE" {
		t.Fatal(calls)
	}
}

func TestCrossPCProjectIdentity(t *testing.T) {
	dir := t.TempDir()
	if err := os.MkdirAll(filepath.Join(dir, ".git"), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, ".git", "config"), []byte("[remote \"origin\"]\n url = https://user:secret@Example.org/org/repo.git?token=private\n"), 0600); err != nil {
		t.Fatal(err)
	}
	key := projectKey(filepath.Join(dir, "app"), map[string]string{})
	if len(key) != 64 || key != originKey("git@example.org:org/repo.git") || strings.Contains(key, "secret") {
		t.Fatal("incorrect normalized origin")
	}
	if key == originKey("git@example.org:other/repo.git") || originKey("/local/repo") != "" {
		t.Fatal("unrelated projects merged")
	}
}
