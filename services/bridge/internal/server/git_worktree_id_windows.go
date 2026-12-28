package server

import (
	"fmt"

	"golang.org/x/sys/windows"
)

// Read the file ID now. os.Lstat on Windows can defer identity lookup
// until os.SameFile is called, by which time a path can name another file.
func worktreeFileID(path string, dir bool) string {
	name, err := windows.UTF16PtrFromString(path)
	if err != nil {
		return ""
	}
	h, err := windows.CreateFile(name, windows.FILE_READ_ATTRIBUTES,
		windows.FILE_SHARE_READ|windows.FILE_SHARE_WRITE|windows.FILE_SHARE_DELETE,
		nil, windows.OPEN_EXISTING, windows.FILE_FLAG_BACKUP_SEMANTICS|windows.FILE_FLAG_OPEN_REPARSE_POINT, 0)
	if err != nil {
		return ""
	}
	defer windows.CloseHandle(h)
	var st windows.ByHandleFileInformation
	if windows.GetFileInformationByHandle(h, &st) != nil || st.FileAttributes&windows.FILE_ATTRIBUTE_REPARSE_POINT != 0 ||
		(st.FileAttributes&windows.FILE_ATTRIBUTE_DIRECTORY != 0) != dir {
		return ""
	}
	return fmt.Sprintf("%x:%x:%x:%x", st.VolumeSerialNumber, st.FileIndexHigh, st.FileIndexLow, st.CreationTime.Nanoseconds())
}
