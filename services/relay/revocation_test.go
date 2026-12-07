package main

import (
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestRevocationListHotReloadAndAuthorize(t *testing.T) {
	dir := t.TempDir()
	revFile := filepath.Join(dir, "revoked.txt")

	hub := NewRelayHubWithTokenKey("admin-sec", "signing-key-123456", true)
	hub.SetRevocationFile(revFile)

	tok, err := IssueRelayToken("signing-key-123456", TokenClaims{
		UID:      "friend01",
		Plan:     "trial",
		MaxNodes: 2,
		Exp:      time.Now().Add(24 * time.Hour).Unix(),
	})
	if err != nil {
		t.Fatalf("issue token: %v", err)
	}

	if _, claims, code, err := hub.authorizeSecretOrToken(tok); err != nil || code != "" || claims.UID != "friend01" {
		t.Fatalf("expected valid token before revocation, got code=%s err=%v", code, err)
	}

	if err := os.WriteFile(revFile, []byte("# comment\nfriend01 # leaked\n"), 0o600); err != nil {
		t.Fatalf("write revoked file: %v", err)
	}
	hub.revoked.reload(true)

	if _, _, code, err := hub.authorizeSecretOrToken(tok); err == nil || code != "token_revoked" {
		t.Fatalf("expected token_revoked, got code=%s err=%v", code, err)
	}

	if err := os.WriteFile(revFile, []byte("# cleared\n"), 0o600); err != nil {
		t.Fatalf("clear revoked file: %v", err)
	}
	hub.revoked.reload(true)

	if _, _, code, err := hub.authorizeSecretOrToken(tok); err != nil || code != "" {
		t.Fatalf("expected token restored after unrevoke, got code=%s err=%v", code, err)
	}
}
