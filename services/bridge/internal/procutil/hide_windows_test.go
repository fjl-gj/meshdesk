//go:build windows

package procutil

import (
	"os/exec"
	"testing"
)

func TestHideWindowSetsFlags(t *testing.T) {
	if got := HideWindow(nil); got != nil {
		t.Fatalf("expected nil, got %v", got)
	}
	cmd := HideWindow(exec.Command("cmd.exe", "/c", "echo", "ok"))
	if cmd.SysProcAttr == nil {
		t.Fatal("expected SysProcAttr to be initialized")
	}
	if !cmd.SysProcAttr.HideWindow {
		t.Fatal("expected HideWindow=true")
	}
	if cmd.SysProcAttr.CreationFlags&createNoWindow == 0 {
		t.Fatalf("expected CREATE_NO_WINDOW flag, got 0x%x", cmd.SysProcAttr.CreationFlags)
	}
}
