package screenqr

import (
	"image"
	"strings"
)

type subImager interface {
	SubImage(r image.Rectangle) image.Image
}

// smartTiles generates overlapping center + quadrant crops for small modal QR codes on large displays.
func smartTiles(img image.Image) []image.Image {
	si, ok := img.(subImager)
	if !ok {
		return nil
	}
	b := img.Bounds()
	w, h := b.Dx(), b.Dy()
	if w < 400 || h < 400 {
		return nil
	}
	rects := []image.Rectangle{
		image.Rect(b.Min.X+w/5, b.Min.Y+h/6, b.Min.X+w*4/5, b.Min.Y+h*5/6), // center 60%
		image.Rect(b.Min.X, b.Min.Y, b.Min.X+w*3/5, b.Min.Y+h*3/5),         // top-left
		image.Rect(b.Min.X+w*2/5, b.Min.Y, b.Max.X, b.Min.Y+h*3/5),         // top-right
		image.Rect(b.Min.X, b.Min.Y+h*2/5, b.Min.X+w*3/5, b.Max.Y),         // bottom-left
		image.Rect(b.Min.X+w*2/5, b.Min.Y+h*2/5, b.Max.X, b.Max.Y),         // bottom-right
	}
	tiles := make([]image.Image, 0, len(rects))
	for _, r := range rects {
		r = r.Intersect(b)
		if r.Dx() >= 120 && r.Dy() >= 120 {
			tiles = append(tiles, si.SubImage(r))
		}
	}
	return tiles
}

func classifyQR(content string) (kind, label string, isURL bool) {
	lc := strings.ToLower(strings.TrimSpace(content))
	isURL = strings.HasPrefix(lc, "https://") || strings.HasPrefix(lc, "http://")
	switch {
	case strings.Contains(lc, "liteapp.weixin.qq.com"):
		return "wechat_liteapp", "微信轻应用 / ClawBot 授权", true
	case strings.Contains(lc, "weixin.qq.com") || strings.Contains(lc, "wechat.com") || strings.HasPrefix(lc, "weixin://"):
		return "wechat_auth", "微信 / 企业微信登录码", isURL
	case isURL && (strings.Contains(lc, "cloud.tencent.com") ||
		strings.Contains(lc, "aliyun.com") ||
		strings.Contains(lc, "github.com") ||
		strings.Contains(lc, "openai.com") ||
		strings.Contains(lc, "feishu.cn") ||
		strings.Contains(lc, "dingtalk.com") ||
		strings.Contains(lc, "oauth") ||
		strings.Contains(lc, "login") ||
		strings.Contains(lc, "auth")):
		return "oauth_url", "平台登录授权链接", true
	case isURL:
		return "url", "网页二维码链接", true
	default:
		return "text", "文本二维码内容", false
	}
}
