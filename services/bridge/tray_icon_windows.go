//go:build desktop && windows

package main

import (
	"syscall"
	"unsafe"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/server"
)

var (
	procCreateIconFromResourceEx = user32.NewProc("CreateIconFromResourceEx")
	procLoadImageW               = user32.NewProc("LoadImageW")
)

func createMeshDeskTrayIcon() syscall.Handle {
	// Prefer the embedded brand icon resource (ID 3 matches Wails AppIconID=3; fallback ID 1).
	if hInst, _, _ := procGetModuleHandle.Call(0); hInst != 0 {
		for _, id := range []uintptr{3, 1} {
			if h, _, _ := procLoadImageW.Call(hInst, id, 1, 32, 32, 0); h != 0 {
				return syscall.Handle(h)
			}
		}
	}
	// Use the same PNG as the embedded UI if the executable has no icon group.
	if raw, err := server.UIAssets().ReadFile("ui_assets/favicon.png"); err == nil && len(raw) > 0 {
		h, _, _ := procCreateIconFromResourceEx.Call(
			uintptr(unsafe.Pointer(&raw[0])), uintptr(len(raw)), 1, 0x00030000, 32, 32, 0,
		)
		if h != 0 {
			return syscall.Handle(h)
		}
	}
	h, _, _ := procLoadIcon.Call(0, uintptr(32512))
	return syscall.Handle(h)
}
