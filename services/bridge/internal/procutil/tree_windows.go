//go:build windows

package procutil

import (
	"os/exec"
	"strconv"
	"time"
)

// KillProcessTree terminates a process and all of its descendant child
// processes silently on Windows using taskkill /T /F.
func KillProcessTree(pid int) error {
	if pid <= 0 {
		return nil
	}
	killCmd := HideWindow(exec.Command("taskkill", "/T", "/F", "/PID", strconv.Itoa(pid)))
	return killCmd.Run()
}

// PrepareProcessTree configures cmd so context cancellation terminates the
// entire spawned process tree and avoids hanging on inherited pipes.
func PrepareProcessTree(cmd *exec.Cmd) *exec.Cmd {
	if cmd == nil {
		return nil
	}
	HideWindow(cmd)
	cmd.WaitDelay = 2 * time.Second
	cmd.Cancel = func() error {
		if cmd.Process == nil {
			return nil
		}
		err := KillProcessTree(cmd.Process.Pid)
		if err != nil {
			_ = cmd.Process.Kill()
		}
		return nil
	}
	return cmd
}
