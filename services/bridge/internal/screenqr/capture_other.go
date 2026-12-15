//go:build !windows

package screenqr

import (
	"fmt"
	"image"
	_ "image/png"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
)

// CaptureScreen captures the current desktop screen on macOS or Linux.
func CaptureScreen() (image.Image, error) {
	tmp := filepath.Join(os.TempDir(), fmt.Sprintf("meshdesk-qr-%d.png", os.Getpid()))
	defer os.Remove(tmp)

	var candidates [][]string
	if runtime.GOOS == "darwin" {
		candidates = [][]string{{"screencapture", "-x", "-t", "png", tmp}}
	} else {
		candidates = [][]string{
			{"grim", tmp},
			{"scrot", "-o", tmp},
			{"gnome-screenshot", "-f", tmp},
			{"import", "-window", "root", tmp},
		}
	}

	var lastErr error
	captured := false
	for _, args := range candidates {
		if _, err := exec.LookPath(args[0]); err != nil {
			lastErr = err
			continue
		}
		if out, err := exec.Command(args[0], args[1:]...).CombinedOutput(); err != nil {
			lastErr = fmt.Errorf("%s: %v (%s)", args[0], err, string(out))
			continue
		}
		captured = true
		break
	}
	if !captured {
		if lastErr == nil {
			lastErr = fmt.Errorf("no screenshot utility available")
		}
		return nil, fmt.Errorf("screen capture unavailable: %w", lastErr)
	}

	f, err := os.Open(tmp)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	img, _, err := image.Decode(f)
	if err != nil {
		return nil, fmt.Errorf("decode screenshot: %w", err)
	}
	return img, nil
}
