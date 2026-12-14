//go:build darwin

package keepawake

import (
	"os"
	"os/exec"
	"strconv"
	"sync"
)

var (
	mu      sync.Mutex
	cmd     *exec.Cmd
	enabled bool
)

func SetEnabled(on bool) bool {
	mu.Lock()
	defer mu.Unlock()
	if on {
		if enabled && cmd != nil && cmd.Process != nil {
			return true
		}
		c := exec.Command("caffeinate", "-i", "-w", strconv.Itoa(os.Getpid()))
		if err := c.Start(); err == nil {
			cmd = c
			enabled = true
			go func(p *exec.Cmd) { _ = p.Wait() }(c)
		}
		return enabled
	}
	if cmd != nil && cmd.Process != nil {
		_ = cmd.Process.Kill()
	}
	cmd = nil
	enabled = false
	return false
}

func Enabled() bool {
	mu.Lock()
	defer mu.Unlock()
	return enabled
}

func Supported() bool { return true }
