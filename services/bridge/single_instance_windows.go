//go:build desktop && windows

package main

import (
	"net/http"
	"os"
	"strings"
	"sync"
	"syscall"
	"time"
	"unsafe"
)

var (
	procCreateMutexW = kernel32.NewProc("CreateMutexW")
	singletonMu      sync.Mutex
	singletonHandle  syscall.Handle
)

const errAlreadyExists = 183

// acquireSingleInstance ensures only one MeshDesk desktop instance runs per user.
// If another instance is already running, it wakes its window and returns false.
func acquireSingleInstance(addr string) bool {
	name, _ := syscall.UTF16PtrFromString(`Local\MeshDeskDesktopSingleton`)
	attempts := 1
	if os.Getenv("MESHDESK_RESTARTING") == "1" {
		attempts = 25 // wait up to ~3.75s for previous process to exit
	}
	for i := 0; i < attempts; i++ {
		h, _, err := procCreateMutexW.Call(0, 0, uintptr(unsafe.Pointer(name)))
		if h == 0 {
			return true
		}
		if errno, ok := err.(syscall.Errno); ok && errno == errAlreadyExists {
			_ = syscall.CloseHandle(syscall.Handle(h))
			if i+1 < attempts {
				time.Sleep(150 * time.Millisecond)
				continue
			}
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
		singletonMu.Lock()
		singletonHandle = syscall.Handle(h)
		singletonMu.Unlock()
		return true
	}
	return false
}

// releaseSingleInstance frees the singleton mutex before spawning a replacement binary.
func releaseSingleInstance() {
	singletonMu.Lock()
	h := singletonHandle
	singletonHandle = 0
	singletonMu.Unlock()
	if h != 0 {
		_ = syscall.CloseHandle(h)
	}
}
