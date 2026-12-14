//go:build !windows && !darwin

package keepawake

import "sync"

var (
	mu      sync.Mutex
	enabled bool
)

func SetEnabled(on bool) bool {
	mu.Lock()
	defer mu.Unlock()
	enabled = on
	return enabled
}

func Enabled() bool {
	mu.Lock()
	defer mu.Unlock()
	return enabled
}

func Supported() bool { return false }
