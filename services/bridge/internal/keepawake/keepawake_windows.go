//go:build windows

package keepawake

import (
	"sync"
	"syscall"
)

const (
	esSystemRequired = 0x00000001
	esContinuous     = 0x80000000
)

var (
	kernel32                    = syscall.NewLazyDLL("kernel32.dll")
	procSetThreadExecutionState = kernel32.NewProc("SetThreadExecutionState")
	mu                          sync.Mutex
	enabled                     bool
)

// SetEnabled toggles preventing OS idle sleep while allowing the screen to lock/turn off.
func SetEnabled(on bool) bool {
	mu.Lock()
	defer mu.Unlock()
	flags := uintptr(esContinuous)
	if on {
		flags |= uintptr(esSystemRequired)
	}
	ret, _, _ := procSetThreadExecutionState.Call(flags)
	if ret != 0 {
		enabled = on
	}
	return enabled
}

// Enabled reports whether system keep-awake is currently active.
func Enabled() bool {
	mu.Lock()
	defer mu.Unlock()
	return enabled
}

// Supported reports whether this OS supports native keep-awake.
func Supported() bool { return true }
