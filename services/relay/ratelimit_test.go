package main

import (
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

func TestRelayAuthRateLimitSEC04(t *testing.T) {
	hub := NewRelayHub("admin-secret", true)
	hub.authLimiter = newIPRateLimiter(3, time.Minute)

	for i := 0; i < 3; i++ {
		req := httptest.NewRequest(http.MethodGet, "/_relay/token/verify", nil)
		req.RemoteAddr = "203.0.113.10:12345"
		req.Header.Set("X-Relay-Secret", "wrong")
		rec := httptest.NewRecorder()
		hub.ServeHTTP(rec, req)
		if rec.Code != http.StatusUnauthorized {
			t.Fatalf("attempt %d: expected 401, got %d", i+1, rec.Code)
		}
	}

	req := httptest.NewRequest(http.MethodGet, "/_relay/token/verify", nil)
	req.RemoteAddr = "203.0.113.10:12345"
	req.Header.Set("X-Relay-Secret", "wrong")
	rec := httptest.NewRecorder()
	hub.ServeHTTP(rec, req)
	if rec.Code != http.StatusTooManyRequests {
		t.Fatalf("expected 429 after rate limit exceeded, got %d", rec.Code)
	}

	// Different IP should still be allowed
	req2 := httptest.NewRequest(http.MethodGet, "/_relay/token/verify", nil)
	req2.RemoteAddr = "203.0.113.11:12345"
	req2.Header.Set("X-Relay-Secret", "admin-secret")
	rec2 := httptest.NewRecorder()
	hub.ServeHTTP(rec2, req2)
	if rec2.Code != http.StatusOK {
		t.Fatalf("expected 200 for separate IP, got %d", rec2.Code)
	}
}
