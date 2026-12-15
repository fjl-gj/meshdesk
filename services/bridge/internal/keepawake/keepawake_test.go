package keepawake

import (
	"sync"
	"testing"
)

func TestSetEnabledConcurrentAndIdempotent(t *testing.T) {
	t.Cleanup(func() { SetEnabled(false) })

	if !SetEnabled(true) && Supported() {
		t.Fatalf("expected SetEnabled(true) to return true on supported OS")
	}
	if Supported() && !Enabled() {
		t.Fatalf("expected Enabled() to be true after SetEnabled(true)")
	}

	var wg sync.WaitGroup
	for i := 0; i < 16; i++ {
		wg.Add(1)
		go func(n int) {
			defer wg.Done()
			SetEnabled(n%2 == 0)
			_ = Enabled()
		}(i)
	}
	wg.Wait()

	SetEnabled(false)
	if Enabled() {
		t.Fatalf("expected Enabled() to be false after SetEnabled(false)")
	}
}
