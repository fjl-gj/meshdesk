//go:build desktop && windows

package main

import (
	"bytes"
	"image"
	"image/color"
	"image/png"
	"syscall"
	"unsafe"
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
	const sz = 32
	img := image.NewNRGBA(image.Rect(0, 0, sz, sz))
	bg := color.NRGBA{R: 37, G: 99, B: 235, A: 255}
	fg := color.NRGBA{R: 255, G: 255, B: 255, A: 255}

	// Rounded square background (radius 7)
	for y := 0; y < sz; y++ {
		for x := 0; x < sz; x++ {
			if insideRoundedRect(x, y, sz, sz, 7) {
				img.SetNRGBA(x, y, bg)
			}
		}
	}
	// Draw clean white "M" mesh monogram
	drawThickLine(img, 8, 23, 8, 9, 2.4, fg)
	drawThickLine(img, 8, 9, 16, 18, 2.2, fg)
	drawThickLine(img, 16, 18, 24, 9, 2.2, fg)
	drawThickLine(img, 24, 9, 24, 23, 2.4, fg)

	var buf bytes.Buffer
	if png.Encode(&buf, img) != nil {
		h, _, _ := procLoadIcon.Call(0, uintptr(32512))
		return syscall.Handle(h)
	}
	raw := buf.Bytes()
	h, _, _ := procCreateIconFromResourceEx.Call(
		uintptr(unsafe.Pointer(&raw[0])),
		uintptr(len(raw)),
		1,
		0x00030000,
		sz,
		sz,
		0,
	)
	if h == 0 {
		h, _, _ = procLoadIcon.Call(0, uintptr(32512))
	}
	return syscall.Handle(h)
}

func insideRoundedRect(x, y, w, h, r int) bool {
	if x >= r && x < w-r || y >= r && y < h-r {
		return true
	}
	cx, cy := r, r
	if x >= w-r {
		cx = w - r - 1
	}
	if y >= h-r {
		cy = h - r - 1
	}
	dx, dy := x-cx, y-cy
	return dx*dx+dy*dy <= r*r
}

func drawThickLine(img *image.NRGBA, x0, y0, x1, y1, radius float64, c color.NRGBA) {
	dx, dy := x1-x0, y1-y0
	l2 := dx*dx + dy*dy
	if l2 == 0 {
		return
	}
	r2 := radius * radius
	b := img.Bounds()
	for y := b.Min.Y; y < b.Max.Y; y++ {
		for x := b.Min.X; x < b.Max.X; x++ {
			t := ((float64(x)-x0)*dx + (float64(y)-y0)*dy) / l2
			if t < 0 {
				t = 0
			} else if t > 1 {
				t = 1
			}
			px, py := x0+t*dx, y0+t*dy
			ddx, ddy := float64(x)-px, float64(y)-py
			if ddx*ddx+ddy*ddy <= r2 {
				img.SetNRGBA(x, y, c)
			}
		}
	}
}
