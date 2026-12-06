package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

func TestIssueAndVerifyRelayToken(t *testing.T) {
	key := "master-signing-key-2026"
	exp := time.Now().Add(24 * time.Hour).Unix()
	tok, err := IssueRelayToken(key, TokenClaims{UID: "alice", Plan: "pro", Exp: exp, MaxNodes: 3})
	if err != nil {
		t.Fatal(err)
	}

	claims, code, err := VerifyRelayToken(key, tok, time.Now())
	if err != nil || code != "" || claims.UID != "alice" || claims.MaxNodes != 3 {
		t.Fatalf("expected valid token, got claims=%+v code=%q err=%v", claims, code, err)
	}

	// Tampered signature must fail.
	if _, code, err := VerifyRelayToken(key, tok+"x", time.Now()); err == nil || code != "invalid_token" {
		t.Fatalf("expected invalid_token for tampered signature, got code=%q err=%v", code, err)
	}

	// Expired token must return token_expired.
	if _, code, err := VerifyRelayToken(key, tok, time.Unix(exp+10, 0)); err == nil || code != "token_expired" {
		t.Fatalf("expected token_expired, got code=%q err=%v", code, err)
	}
}

func TestRelayHubTokenVerifyAndAdminIsolation(t *testing.T) {
	hub := NewRelayHubWithTokenKey("admin-secret", "token-signing-key", false)
	tok, err := IssueRelayToken("token-signing-key", TokenClaims{
		UID:      "bob",
		Plan:     "trial",
		Exp:      time.Now().Add(7 * 24 * time.Hour).Unix(),
		MaxNodes: 2,
	})
	if err != nil {
		t.Fatal(err)
	}

	// 1. Verify cloud token endpoint.
	req := httptest.NewRequest(http.MethodGet, "/_relay/token/verify", nil)
	req.Header.Set("X-Relay-Secret", tok)
	rec := httptest.NewRecorder()
	hub.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 verify, got %d %s", rec.Code, rec.Body.String())
	}
	var res map[string]any
	_ = json.Unmarshal(rec.Body.Bytes(), &res)
	if res["valid"] != true || res["mode"] != "cloud" || res["uid"] != "bob" {
		t.Fatalf("unexpected verify payload: %+v", res)
	}

	// 2. Verify self-host admin secret still works.
	req2 := httptest.NewRequest(http.MethodGet, "/_relay/token/verify", nil)
	req2.Header.Set("X-Relay-Secret", "admin-secret")
	rec2 := httptest.NewRecorder()
	hub.ServeHTTP(rec2, req2)
	if rec2.Code != http.StatusOK {
		t.Fatalf("expected 200 admin verify, got %d", rec2.Code)
	}

	// 3. Managed tenant token MUST NOT be allowed to trigger /_relay/update.
	req3 := httptest.NewRequest(http.MethodPost, "/_relay/update", nil)
	req3.Header.Set("X-Relay-Secret", tok)
	rec3 := httptest.NewRecorder()
	hub.ServeHTTP(rec3, req3)
	if rec3.Code != http.StatusForbidden {
		t.Fatalf("expected 403 when tenant calls /_relay/update, got %d", rec3.Code)
	}
}
