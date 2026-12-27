package server

import (
	"os"

	"golang.org/x/sys/windows"
)

// An index.lock only excludes Git writers. A Windows reader without
// FILE_SHARE_DELETE can still prevent replacing the index. Reserve delete
// access across the final checkout/update-ref, after all readers we own
// have finished. The Git child reads only its private GIT_INDEX_FILE.
func reserveIndexReplacement(index string) (func(), error) {
	name, err := windows.UTF16PtrFromString(index)
	if err != nil {
		return nil, err
	}
	attrs, err := windows.GetFileAttributes(name)
	if os.IsNotExist(err) {
		return nil, nil // Initial commit.
	}
	if err != nil || attrs&(windows.FILE_ATTRIBUTE_DIRECTORY|windows.FILE_ATTRIBUTE_READONLY|windows.FILE_ATTRIBUTE_REPARSE_POINT) != 0 {
		return nil, errGitIndexBusy
	}
	h, err := windows.CreateFile(name, windows.DELETE, 0, nil, windows.OPEN_EXISTING, windows.FILE_ATTRIBUTE_NORMAL, 0)
	if err != nil {
		return nil, errGitIndexBusy
	}
	return func() { _ = windows.CloseHandle(h) }, nil
}
