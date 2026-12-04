//go:build !windows

package procutil

import (
	"os/exec"
	"syscall"
	"time"
)

// KillProcessTree terminates a process group on Unix platforms.
func KillProcessTree(pid int) error {
	if pid <= 0 {
		return nil
	}
	return syscall.Kill(-pid, syscall.SIGKILL)
}

// PrepareProcessTree places cmd in its own process group so context
// cancellation terminates the entire spawned process tree cleanly.
func PrepareProcessTree(cmd *exec.Cmd) *exec.Cmd {
	if cmd == nil {
		return nil
	}
	if cmd.SysProcAttr == nil {
		cmd.SysProcAttr = &syscall.SysProcAttr{}
	}
	cmd.SysProcAttr.Setpgid = true
	cmd.WaitDelay = 2 * time.Second
	cmd.Cancel = func() error {
		if cmd.Process == nil {
			return nil
		}
		if err := KillProcessTree(cmd.Process.Pid); err != nil {
			_ = cmd.Process.Kill()
		}
		return nil
	}
	return cmd
}
