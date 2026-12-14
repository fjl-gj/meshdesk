//go:build desktop && windows

package main

import (
	"runtime"
	"sync"
	"syscall"
	"unsafe"
)

func hasSystemTray() bool { return true }

var (
	user32               = syscall.NewLazyDLL("user32.dll")
	shell32              = syscall.NewLazyDLL("shell32.dll")
	kernel32             = syscall.NewLazyDLL("kernel32.dll")
	procRegisterClassEx  = user32.NewProc("RegisterClassExW")
	procCreateWindowEx   = user32.NewProc("CreateWindowExW")
	procDefWindowProc    = user32.NewProc("DefWindowProcW")
	procGetMessage       = user32.NewProc("GetMessageW")
	procTranslateMessage = user32.NewProc("TranslateMessage")
	procDispatchMessage  = user32.NewProc("DispatchMessageW")
	procPostMessage      = user32.NewProc("PostMessageW")
	procDestroyWindow    = user32.NewProc("DestroyWindow")
	procPostQuitMessage  = user32.NewProc("PostQuitMessage")
	procDestroyIcon      = user32.NewProc("DestroyIcon")
	procLoadIcon         = user32.NewProc("LoadIconW")
	procCreatePopupMenu  = user32.NewProc("CreatePopupMenu")
	procAppendMenu       = user32.NewProc("AppendMenuW")
	procTrackPopupMenu   = user32.NewProc("TrackPopupMenu")
	procDestroyMenu      = user32.NewProc("DestroyMenu")
	procGetCursorPos     = user32.NewProc("GetCursorPos")
	procSetForeground    = user32.NewProc("SetForegroundWindow")
	procShellNotifyIcon  = shell32.NewProc("Shell_NotifyIconW")
	procGetModuleHandle  = kernel32.NewProc("GetModuleHandleW")
)

const (
	wmUser          = 0x0400
	wmTrayCallback  = wmUser + 42
	wmCommand       = 0x0111
	wmClose               = 0x0010
	wmDestroy             = 0x0002
	wmPowerBroadcast      = 0x0218
	pbtApmResumeSuspend   = 0x0007
	pbtApmResumeAutomatic = 0x0012
	wmLButtonUp     = 0x0202
	wmLButtonDblClk = 0x0203
	wmRButtonUp     = 0x0205
	nimAdd          = 0x00000000
	nimDelete       = 0x00000002
	nifMessage      = 0x00000001
	nifIcon         = 0x00000002
	nifTip          = 0x00000004
	mfString        = 0x00000000
	tpmRightButton  = 0x0002
	tpmReturnCmd    = 0x0100
	cmdTrayShow     = 1001
	cmdTrayQuit     = 1002
)

type wndClassEx struct {
	cbSize        uint32
	style         uint32
	lpfnWndProc   uintptr
	cbClsExtra    int32
	cbWndExtra    int32
	hInstance     syscall.Handle
	hIcon         syscall.Handle
	hCursor       syscall.Handle
	hbrBackground syscall.Handle
	lpszMenuName  *uint16
	lpszClassName *uint16
	hIconSm       syscall.Handle
}

type point struct{ x, y int32 }

type msgStruct struct {
	hwnd    syscall.Handle
	message uint32
	wParam  uintptr
	lParam  uintptr
	time    uint32
	pt      point
}

type notifyIconData struct {
	cbSize           uint32
	hWnd             syscall.Handle
	uID              uint32
	uFlags           uint32
	uCallbackMessage uint32
	hIcon            syscall.Handle
	szTip            [128]uint16
}
var (
	trayMu     sync.Mutex
	trayHwnd   syscall.Handle
	trayOnShow func()
	trayOnQuit func()
	trayOnWake func()
	trayNID    notifyIconData
)

func SetTrayPowerWakeHandler(fn func()) {
	trayMu.Lock()
	trayOnWake = fn
	trayMu.Unlock()
}

func trayWndProc(hwnd syscall.Handle, msg uint32, wParam, lParam uintptr) uintptr {
	switch msg {
	case wmTrayCallback:
		switch lParam {
		case wmLButtonUp, wmLButtonDblClk:
			if trayOnShow != nil {
				go trayOnShow()
			}
		case wmRButtonUp:
			showTrayMenu(hwnd)
		}
		return 0
	case wmPowerBroadcast:
		if wParam == pbtApmResumeAutomatic || wParam == pbtApmResumeSuspend {
			trayMu.Lock()
			fn := trayOnWake
			trayMu.Unlock()
			if fn != nil {
				go fn()
			}
		}
		return 1
	case wmClose:
		procDestroyWindow.Call(uintptr(hwnd))
		return 0
	case wmDestroy:
		procPostQuitMessage.Call(0)
		return 0
	}
	ret, _, _ := procDefWindowProc.Call(uintptr(hwnd), uintptr(msg), wParam, lParam)
	return ret
}

func showTrayMenu(hwnd syscall.Handle) {
	hMenu, _, _ := procCreatePopupMenu.Call()
	if hMenu == 0 {
		return
	}
	defer procDestroyMenu.Call(hMenu)
	showLbl, _ := syscall.UTF16PtrFromString("打开 MeshDesk")
	quitLbl, _ := syscall.UTF16PtrFromString("退出 MeshDesk")
	procAppendMenu.Call(hMenu, mfString, cmdTrayShow, uintptr(unsafe.Pointer(showLbl)))
	procAppendMenu.Call(hMenu, mfString, cmdTrayQuit, uintptr(unsafe.Pointer(quitLbl)))

	var pt point
	procGetCursorPos.Call(uintptr(unsafe.Pointer(&pt)))
	procSetForeground.Call(uintptr(hwnd))
	cmd, _, _ := procTrackPopupMenu.Call(
		hMenu,
		tpmRightButton|tpmReturnCmd,
		uintptr(pt.x),
		uintptr(pt.y),
		0,
		uintptr(hwnd),
		0,
	)
	switch cmd {
	case cmdTrayShow:
		if trayOnShow != nil {
			go trayOnShow()
		}
	case cmdTrayQuit:
		if trayOnQuit != nil {
			go trayOnQuit()
		}
	}
}

func startSystemTray(onShow, onQuit func()) {
	trayMu.Lock()
	if trayHwnd != 0 {
		trayMu.Unlock()
		return
	}
	trayOnShow = onShow
	trayOnQuit = onQuit
	trayMu.Unlock()

	go func() {
		runtime.LockOSThread()
		defer runtime.UnlockOSThread()

		hInst, _, _ := procGetModuleHandle.Call(0)
		clsName, _ := syscall.UTF16PtrFromString("MeshDeskTrayWndClass")
		wc := wndClassEx{
			cbSize:        uint32(unsafe.Sizeof(wndClassEx{})),
			lpfnWndProc:   syscall.NewCallback(trayWndProc),
			hInstance:     syscall.Handle(hInst),
			lpszClassName: clsName,
		}
		procRegisterClassEx.Call(uintptr(unsafe.Pointer(&wc)))

		hwnd, _, _ := procCreateWindowEx.Call(
			0, uintptr(unsafe.Pointer(clsName)), 0, 0,
			0, 0, 0, 0, 0, 0, hInst, 0,
		)
		if hwnd == 0 {
			return
		}
		hIcon := createMeshDeskTrayIcon()
		nid := notifyIconData{
			cbSize:           uint32(unsafe.Sizeof(notifyIconData{})),
			hWnd:             syscall.Handle(hwnd),
			uID:              1,
			uFlags:           nifMessage | nifIcon | nifTip,
			uCallbackMessage: wmTrayCallback,
			hIcon:            hIcon,
		}
		tip, _ := syscall.UTF16FromString("MeshDesk — E2EE Agent 控制台")
		copy(nid.szTip[:], tip)

		trayMu.Lock()
		trayHwnd = syscall.Handle(hwnd)
		trayNID = nid
		trayMu.Unlock()

		procShellNotifyIcon.Call(nimAdd, uintptr(unsafe.Pointer(&nid)))
		var m msgStruct
		for {
			r, _, _ := procGetMessage.Call(uintptr(unsafe.Pointer(&m)), 0, 0, 0)
			if int32(r) <= 0 {
				break
			}
			procTranslateMessage.Call(uintptr(unsafe.Pointer(&m)))
			procDispatchMessage.Call(uintptr(unsafe.Pointer(&m)))
		}
		procShellNotifyIcon.Call(nimDelete, uintptr(unsafe.Pointer(&nid)))
		if hIcon != 0 {
			procDestroyIcon.Call(uintptr(hIcon))
		}
	}()
}

func stopSystemTray() {
	trayMu.Lock()
	hwnd := trayHwnd
	nid := trayNID
	trayHwnd = 0
	trayMu.Unlock()
	if hwnd != 0 {
		procShellNotifyIcon.Call(nimDelete, uintptr(unsafe.Pointer(&nid)))
		procPostMessage.Call(uintptr(hwnd), wmClose, 0, 0)
	}
}
