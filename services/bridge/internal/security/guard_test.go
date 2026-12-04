package security

import "testing"

func TestRateLimiterAccumulatesFailuresAndBlocksAtThreshold(t *testing.T) {
	rl := NewRateLimiter()
	ip := "198.51.100.7"

	// Failures 1..4 must persist across interleaved IsBlocked() checks (regression test).
	for i := 1; i <= 4; i++ {
		if rl.IsBlocked(ip) {
			t.Fatalf("IP should not be blocked before failure %d", i)
		}
		rl.RecordFailure(ip)
		if rl.IsBlocked(ip) {
			t.Fatalf("IP should not be blocked after only %d failures", i)
		}
	}

	// 5th failure must trigger block.
	rl.RecordFailure(ip)
	if !rl.IsBlocked(ip) {
		t.Fatalf("expected IP to be blocked after 5 failures")
	}

	// Successful auth resets the bucket.
	rl.Reset(ip)
	if rl.IsBlocked(ip) {
		t.Fatalf("expected IP to be unblocked after Reset")
	}
}
