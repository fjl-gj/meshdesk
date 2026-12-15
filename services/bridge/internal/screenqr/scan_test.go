package screenqr

import (
	"encoding/base64"
	"image"
	"image/color"
	"image/draw"
	"os"
	"testing"

	qrenc "github.com/skip2/go-qrcode"
)

func TestScanImageDetectsMultipleQRCodes(t *testing.T) {
	canvas := image.NewRGBA(image.Rect(0, 0, 1280, 720))
	draw.Draw(canvas, canvas.Bounds(), &image.Uniform{color.RGBA{24, 24, 28, 255}}, image.Point{}, draw.Src)

	q1, err := qrenc.New("https://liteapp.weixin.qq.com/q/7GiQu1?qrcode=abc123&bot_type=3", qrenc.Medium)
	if err != nil {
		t.Fatal(err)
	}
	img1 := q1.Image(220)
	draw.Draw(canvas, image.Rect(180, 220, 400, 440), img1, img1.Bounds().Min, draw.Src)

	q2, err := qrenc.New("https://cloud.tencent.com/login/qr?token=xyz999", qrenc.Medium)
	if err != nil {
		t.Fatal(err)
	}
	img2 := q2.Image(220)
	draw.Draw(canvas, image.Rect(760, 220, 980, 440), img2, img2.Bounds().Min, draw.Src)

	res := ScanImage(canvas)
	if len(res.Codes) != 2 {
		t.Fatalf("expected 2 QR codes, got %d (%+v)", len(res.Codes), res.Codes)
	}
	seenKind := map[string]bool{}
	for _, c := range res.Codes {
		seenKind[c.Kind] = true
		if !c.IsURL {
			t.Errorf("expected IsURL=true for %q", c.Content)
		}
		raw, err := base64.StdEncoding.DecodeString(c.PNGBase64)
		if err != nil || len(raw) < 100 {
			t.Errorf("expected valid re-encoded PNG for %q, err=%v len=%d", c.Content, err, len(raw))
		}
	}
	if !seenKind["wechat_liteapp"] || !seenKind["oauth_url"] {
		t.Fatalf("unexpected kinds: %+v", seenKind)
	}
}

func TestLiveDesktopCaptureSmoke(t *testing.T) {
	if os.Getenv("MESHDESK_LIVE_SCREEN_TEST") != "1" {
		t.Skip("set MESHDESK_LIVE_SCREEN_TEST=1 to run live OS screen capture smoke test")
	}
	res, err := CaptureAndScan()
	if err != nil {
		t.Fatalf("CaptureAndScan failed: %v", err)
	}
	if res.ScreenWidth <= 0 || res.ScreenHeight <= 0 {
		t.Fatalf("invalid screen size: %dx%d", res.ScreenWidth, res.ScreenHeight)
	}
	t.Logf("LIVE_CAPTURE_OK size=%dx%d codes=%d", res.ScreenWidth, res.ScreenHeight, len(res.Codes))
}
