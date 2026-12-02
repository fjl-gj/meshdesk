//go:build desktop && windows

package main

import (
	"net/http"
	"strings"
	"syscall"
	"time"
	"unsafe"
)

var procCreateMutexW = kernel32.NewProc("CreateMutexW")

const errAlreadyExists = 183

// acquireSingleInstance ensures only one MeshDesk desktop instance runs per user.
// If another instance is already running, it wakes its window and returns false.
func acquireSingleInstance(addr string) bool {
	name, _ := syscall.UTF16PtrFromString(`Local\MeshDeskDesktopSingleton`)
	h, _, err := procCreateMutexW.Call(0, 0, uintptr(unsafe.Pointer(name)))
	if h == 0 {
		return true
	}
	if errno, ok := err.(syscall.Errno); ok && errno == errAlreadyExists {
		port := "7890"
		if idx := strings.LastIndex(addr, ":"); idx >= 0 && idx+1 < len(addr) {
			port = addr[idx+1:]
		}
		c := &http.Client{Timeout: 2 * time.Second}
		resp, reqErr := c.Post("http://127.0.0.1:"+port+"/local/window/show", "application/json", nil)
		if reqErr == nil {
			resp.Body.Close()
		}
		return false
	}
	return true
}
