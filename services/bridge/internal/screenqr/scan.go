package screenqr

import (
	"encoding/base64"
	"image"
	"strings"
	"time"

	"github.com/makiuchi-d/gozxing"
	qrreader "github.com/makiuchi-d/gozxing/multi/qrcode"
	singleqr "github.com/makiuchi-d/gozxing/qrcode"
	qrenc "github.com/skip2/go-qrcode"
)

type DetectedQR struct {
	Index     int    `json:"index"`
	Content   string `json:"content"`
	Kind      string `json:"kind"`      // wechat_liteapp | wechat_auth | oauth_url | url | text
	Label     string `json:"label"`
	IsURL     bool   `json:"isUrl"`
	PNGBase64 string `json:"pngBase64"`
}

type ScanResult struct {
	CapturedAt   string       `json:"capturedAt"`
	ScreenWidth  int          `json:"screenWidth"`
	ScreenHeight int          `json:"screenHeight"`
	Codes        []DetectedQR `json:"codes"`
}

// CaptureAndScan captures the live desktop screen and extracts all QR codes.
func CaptureAndScan() (*ScanResult, error) {
	img, err := CaptureScreen()
	if err != nil {
		return nil, err
	}
	return ScanImage(img), nil
}

// ScanImage decodes all QR codes visible in img and re-renders crisp black-on-white PNGs.
func ScanImage(img image.Image) *ScanResult {
	b := img.Bounds()
	out := &ScanResult{
		CapturedAt:   time.Now().UTC().Format(time.RFC3339),
		ScreenWidth:  b.Dx(),
		ScreenHeight: b.Dy(),
		Codes:        []DetectedQR{},
	}
	hints := map[gozxing.DecodeHintType]interface{}{
		gozxing.DecodeHintType_TRY_HARDER: true,
	}
	seen := make(map[string]struct{})
	addText := func(raw string) {
		txt := strings.TrimSpace(raw)
		if txt == "" {
			return
		}
		if _, dup := seen[txt]; dup {
			return
		}
		seen[txt] = struct{}{}
		kind, label, isURL := classifyQR(txt)
		pngBytes, err := qrenc.Encode(txt, qrenc.Medium, 320)
		b64 := ""
		if err == nil {
			b64 = base64.StdEncoding.EncodeToString(pngBytes)
		}
		out.Codes = append(out.Codes, DetectedQR{
			Index:     len(out.Codes) + 1,
			Content:   txt,
			Kind:      kind,
			Label:     label,
			IsURL:     isURL,
			PNGBase64: b64,
		})
	}

	multiReader := qrreader.NewQRCodeMultiReader()
	singleReader := singleqr.NewQRCodeReader()
	scanSub := func(sub image.Image) {
		bmp, err := gozxing.NewBinaryBitmapFromImage(sub)
		if err != nil {
			return
		}
		if resList, err := multiReader.DecodeMultiple(bmp, hints); err == nil {
			for _, r := range resList {
				if r != nil {
					addText(r.GetText())
				}
			}
		}
		if r, err := singleReader.Decode(bmp, hints); err == nil && r != nil {
			addText(r.GetText())
		}
	}

	scanSub(img)
	if len(out.Codes) == 0 {
		for _, tile := range smartTiles(img) {
			scanSub(tile)
		}
	}
	return out
}
