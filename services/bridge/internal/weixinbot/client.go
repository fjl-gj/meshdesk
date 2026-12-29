package weixinbot

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strings"
	"sync/atomic"
	"time"
)

const (
	channelVersion = "1.0.0"
	maxWeChatRunes = 1600
)

type Client struct {
	baseURL     string
	shortClient *http.Client
	pollClient  *http.Client
	msgSeq      atomic.Int64
}

func NewClient(baseURL string) *Client {
	return &Client{
		baseURL:     normalizeBaseURL(baseURL),
		shortClient: &http.Client{Timeout: 15 * time.Second},
		pollClient:  &http.Client{Timeout: 45 * time.Second},
	}
}

func normalizeBaseURL(raw string) string {
	u := strings.TrimRight(strings.TrimSpace(raw), "/")
	if u == "" {
		return DefaultBaseURL
	}
	return u
}

func randomWeChatUIN() string {
	var b [4]byte
	_, _ = rand.Read(b[:])
	return base64.StdEncoding.EncodeToString(b[:])
}

func (c *Client) doJSON(ctx context.Context, cli *http.Client, method, endpoint, token string, body any) ([]byte, int, error) {
	var r io.Reader
	if body != nil {
		raw, err := json.Marshal(body)
		if err != nil {
			return nil, 0, err
		}
		r = bytes.NewReader(raw)
	}
	req, err := http.NewRequestWithContext(ctx, method, endpoint, r)
	if err != nil {
		return nil, 0, err
	}
	req.Header.Set("iLink-App-ClientVersion", "1")
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	if token != "" {
		req.Header.Set("AuthorizationType", "ilink_bot_token")
		req.Header.Set("Authorization", "Bearer "+token)
		req.Header.Set("X-WECHAT-UIN", randomWeChatUIN())
	}
	resp, err := cli.Do(req)
	if err != nil {
		return nil, 0, err
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(io.LimitReader(resp.Body, 2<<20))
	return data, resp.StatusCode, err
}

func (c *Client) FetchQRCode(ctx context.Context) (QRCodeResp, error) {
	ep := c.baseURL + "/ilink/bot/get_bot_qrcode?bot_type=3"
	data, code, err := c.doJSON(ctx, c.shortClient, http.MethodGet, ep, "", nil)
	if err != nil {
		return QRCodeResp{}, err
	}
	if code != http.StatusOK {
		return QRCodeResp{}, fmt.Errorf("get_bot_qrcode HTTP %d", code)
	}
	var out QRCodeResp
	if err := json.Unmarshal(data, &out); err != nil {
		return QRCodeResp{}, err
	}
	if out.QRCode == "" || out.QRCodeImgContent == "" {
		return QRCodeResp{}, fmt.Errorf("empty qrcode payload (ret=%d)", out.Ret)
	}
	return out, nil
}

func (c *Client) PollQRStatus(ctx context.Context, qrcode string) (QRStatusResp, error) {
	ep := c.baseURL + "/ilink/bot/get_qrcode_status?qrcode=" + url.QueryEscape(qrcode)
	data, code, err := c.doJSON(ctx, c.pollClient, http.MethodGet, ep, "", nil)
	if err != nil {
		return QRStatusResp{}, err
	}
	if code != http.StatusOK {
		return QRStatusResp{}, fmt.Errorf("get_qrcode_status HTTP %d", code)
	}
	var out QRStatusResp
	if err := json.Unmarshal(data, &out); err != nil {
		return QRStatusResp{}, err
	}
	return out, nil
}

func (c *Client) GetUpdates(ctx context.Context, base, token, buf string) (UpdatesResp, error) {
	ep := normalizeBaseURL(base) + "/ilink/bot/getupdates"
	payload := map[string]any{
		"get_updates_buf": buf,
		"base_info":       map[string]string{"channel_version": channelVersion},
	}
	data, code, err := c.doJSON(ctx, c.pollClient, http.MethodPost, ep, token, payload)
	if err != nil {
		return UpdatesResp{}, err
	}
	if code != http.StatusOK {
		return UpdatesResp{}, fmt.Errorf("getupdates HTTP %d", code)
	}
	var out UpdatesResp
	if err := json.Unmarshal(data, &out); err != nil {
		return UpdatesResp{}, err
	}
	if out.ErrCode != 0 {
		return out, fmt.Errorf("getupdates errcode=%d %s", out.ErrCode, out.ErrMsg)
	}
	return out, nil
}

func (c *Client) SendMessage(ctx context.Context, base, token, toUser, contextToken, text string) error {
	ep := normalizeBaseURL(base) + "/ilink/bot/sendmessage"
	cid := fmt.Sprintf("md-%d-%d", time.Now().UnixMilli(), c.msgSeq.Add(1))
	payload := map[string]any{
		"msg": map[string]any{
			"from_user_id":  "",
			"to_user_id":    toUser,
			"client_id":     cid,
			"message_type":  2,
			"message_state": 2,
			"context_token": contextToken,
			"item_list": []map[string]any{
				{"type": 1, "text_item": map[string]string{"text": text}},
			},
		},
		"base_info": map[string]string{"channel_version": channelVersion},
	}
	data, code, err := c.doJSON(ctx, c.shortClient, http.MethodPost, ep, token, payload)
	if err != nil {
		return err
	}
	if code != http.StatusOK {
		return fmt.Errorf("sendmessage HTTP %d", code)
	}
	var ack struct {
		Ret       *int        `json:"ret"`
		ErrCode   *int        `json:"errcode"`
		MessageID json.Number `json:"message_id"`
	}
	if json.Unmarshal(data, &ack) != nil || (ack.Ret == nil && ack.ErrCode == nil && (ack.MessageID == "" || ack.MessageID == "0")) ||
		(ack.Ret != nil && *ack.Ret != 0) || (ack.ErrCode != nil && *ack.ErrCode != 0) {
		return fmt.Errorf("sendmessage was not acknowledged")
	}
	return nil
}

func (c *Client) SendTextSplit(ctx context.Context, base, token, toUser, contextToken, text string) error {
	chunks := splitWeChatText(text, maxWeChatRunes)
	for _, ch := range chunks {
		if err := c.SendMessage(ctx, base, token, toUser, contextToken, ch); err != nil {
			return err
		}
	}
	return nil
}

func (c *Client) SendTyping(ctx context.Context, base, token, toUser, contextToken string) {
	if strings.TrimSpace(toUser) == "" || strings.TrimSpace(token) == "" {
		return
	}
	ep := normalizeBaseURL(base) + "/ilink/bot/sendtyping"
	payload := map[string]any{
		"ilink_user_id": toUser,
		"context_token": contextToken,
		"status":        1,
		"base_info":     map[string]string{"channel_version": channelVersion},
	}
	_, _, _ = c.doJSON(ctx, c.shortClient, http.MethodPost, ep, token, payload)
}

func splitWeChatText(text string, limit int) []string {
	text = strings.TrimSpace(text)
	if text == "" {
		return nil
	}
	runes := []rune(text)
	if limit <= 0 || len(runes) <= limit {
		return []string{text}
	}
	var out []string
	for len(runes) > limit {
		cut := limit
		for i := limit - 1; i > limit/2; i-- {
			if runes[i] == '\n' {
				cut = i
				break
			}
		}
		part := strings.TrimSpace(string(runes[:cut]))
		if part != "" {
			out = append(out, part)
		}
		runes = runes[cut:]
		for len(runes) > 0 && (runes[0] == '\n' || runes[0] == '\r') {
			runes = runes[1:]
		}
	}
	if rem := strings.TrimSpace(string(runes)); rem != "" {
		out = append(out, rem)
	}
	return out
}
