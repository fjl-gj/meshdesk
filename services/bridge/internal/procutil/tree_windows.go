//go:build windows

package procutil

import (
	"os/exec"
	"strconv"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"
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

// cancelChildTree is used only for the live child owned by exec.Cmd. Starting
// taskkill can itself block for seconds when Windows is under heavy load.
// Pin process handles and verify creation times before following parent IDs
// because Windows can reuse IDs while older descendants are still running.
func cancelChildTree(pid uint32) error {
	snap, err := windows.CreateToolhelp32Snapshot(windows.TH32CS_SNAPPROCESS, 0)
	if err != nil {
		return err
	}
	defer windows.CloseHandle(snap)
	var entry windows.ProcessEntry32
	entry.Size = uint32(unsafe.Sizeof(entry))
	children := make(map[uint32][]uint32)
	for err = windows.Process32First(snap, &entry); err == nil; err = windows.Process32Next(snap, &entry) {
		children[entry.ParentProcessID] = append(children[entry.ParentProcessID], entry.ProcessID)
	}
	if err != windows.ERROR_NO_MORE_FILES {
		return err
	}
	return terminateDescendants(pid, 0, children)
}

func terminateDescendants(pid uint32, parentStart int64, children map[uint32][]uint32) error {
	h, err := windows.OpenProcess(windows.PROCESS_QUERY_LIMITED_INFORMATION|windows.PROCESS_TERMINATE, false, pid)
	if err == windows.ERROR_INVALID_PARAMETER {
		return nil
	} // Already exited.
	if err != nil {
		return err
	}
	defer windows.CloseHandle(h)
	var started, exited, kernel, user windows.Filetime
	if err = windows.GetProcessTimes(h, &started, &exited, &kernel, &user); err != nil {
		return err
	}
	if started.Nanoseconds() < parentStart || exited != (windows.Filetime{}) {
		return nil
	}
	descendants := children[pid]
	delete(children, pid)
	for _, child := range descendants {
		if err = terminateDescendants(child, started.Nanoseconds(), children); err != nil {
			return err
		}
	}
	return windows.TerminateProcess(h, 1)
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
		if err := cancelChildTree(uint32(cmd.Process.Pid)); err != nil {
			if err := KillProcessTree(cmd.Process.Pid); err != nil {
				_ = cmd.Process.Kill()
			}
		}
		return nil
	}
	return cmd
}
