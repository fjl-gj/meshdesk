//go:build !windows

package server

import (
	"fmt"
	"os"
	"syscall"
)

func worktreeFileID(path string, dir bool) string {
	st, err := os.Lstat(path)
	if err != nil || (dir && !st.IsDir()) || (!dir && !st.Mode().IsRegular()) {
		return ""
	}
	info, ok := st.Sys().(*syscall.Stat_t)
	if !ok {
		return ""
	}
	// Git rewrites the link files on recreation. Directory timestamps,
	// by contrast, also change when taking the lock or reserving a backup.
	if dir {
		return fmt.Sprintf("%x:%x", info.Dev, info.Ino)
	}
	return fmt.Sprintf("%x:%x:%x", info.Dev, info.Ino, st.ModTime().UnixNano())
}
