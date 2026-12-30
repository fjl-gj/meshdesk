package main

import (
	"net/http/httptest"
	"testing"
)

func TestDeliveryTraceIsOptInAndDoesNotExposeTheRequest(t *testing.T) {
	r := httptest.NewRequest("POST", "/r/host/api/v1/sessions/private/messages", nil)
	r.Header.Set("X-MeshDesk-Nonce", "0123456789abcdef01234567")
	t.Setenv("MESHDESK_TRACE_DELIVERY", "")
	if messageTrace(r) != "" {
		t.Fatal("enabled by default")
	}
	t.Setenv("MESHDESK_TRACE_DELIVERY", "1")
	if got := messageTrace(r); got != "8865fea8edb6" {
		t.Fatalf("unexpected code %q", got)
	}
	r.Method = "GET"
	if messageTrace(r) != "" {
		t.Fatal("tracing reads")
	}
	r.Method = "POST"
	r.URL.Path = "/r/host/api/v1/sessions/private/cancel"
	if messageTrace(r) != "" {
		t.Fatal("tracing other routes")
	}
}
