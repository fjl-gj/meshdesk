//go:build windows

package keepawake

import (
	"runtime"
	"sync"
	"syscall"
	"time"
)

const (
	esSystemRequired   = 0x00000001
	esAwaymodeRequired = 0x00000040
	esContinuous       = 0x80000000
)

var (
	kernel32                    = syscall.NewLazyDLL("kernel32.dll")
	procSetThreadExecutionState = kernel32.NewProc("SetThreadExecutionState")

	mu      sync.Mutex
	enabled bool
	cmdCh   chan bool
	once    sync.Once
)

func ensureWorker() {
	once.Do(func() {
		cmdCh = make(chan bool, 4)
		go func() {
			// SetThreadExecutionState is per-OS-thread on Windows; pin this goroutine permanently.
			runtime.LockOSThread()
			defer runtime.UnlockOSThread()

			active := false
			ticker := time.NewTicker(45 * time.Second)
			defer ticker.Stop()

			apply := func(on bool) {
				flags := uintptr(esContinuous)
				if on {
					flags |= uintptr(esSystemRequired | esAwaymodeRequired)
				}
				ret, _, _ := procSetThreadExecutionState.Call(flags)
				if ret == 0 && on {
					// Fallback without ES_AWAYMODE_REQUIRED on systems that disallow away mode.
					ret, _, _ = procSetThreadExecutionState.Call(uintptr(esContinuous | esSystemRequired))
				}
				if ret != 0 {
					active = on
				}
			}

			for {
				select {
				case want := <-cmdCh:
					apply(want)
				case <-ticker.C:
					if active {
						apply(true)
					}
				}
			}
		}()
	})
}

// SetEnabled toggles preventing OS idle sleep while allowing the screen to lock/turn off.
func SetEnabled(on bool) bool {
	ensureWorker()
	mu.Lock()
	enabled = on
	mu.Unlock()
	select {
	case cmdCh <- on:
	default:
		// Drain stale command and send latest desired state.
		select {
		case <-cmdCh:
		default:
		}
		cmdCh <- on
	}
	return on
}

// Enabled reports whether system keep-awake is currently active.
func Enabled() bool {
	mu.Lock()
	defer mu.Unlock()
	return enabled
}

// Supported reports whether this OS supports native keep-awake.
func Supported() bool { return true }
