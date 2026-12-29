// Package telegrambot connects one local Bridge to a dedicated Telegram bot.
// It does not expose a webhook or send credentials to a MeshDesk service.
package telegrambot

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"regexp"
	"strings"
	"time"
)

type user struct {
	ID        int64  `json:"id"`
	Username  string `json:"username"`
	FirstName string `json:"first_name,omitempty"`
	LastName  string `json:"last_name,omitempty"`
	Bot       bool   `json:"is_bot"`
	Topics    bool   `json:"has_topics_enabled"`
	Sidebar   bool   `json:"has_topic_sidebar"`
}
type message struct {
	ID     int64 `json:"message_id"`
	Thread int64 `json:"message_thread_id"`
	Date   int64 `json:"date"`
	From   user  `json:"from"`
	Chat   struct {
		ID   int64  `json:"id"`
		Type string `json:"type"`
	} `json:"chat"`
	Text  string `json:"text"`
	Reply *struct {
		ID int64 `json:"message_id"`
	} `json:"reply_to_message"`
	Forward json.RawMessage `json:"forward_origin,omitempty"`
	Closed  json.RawMessage `json:"forum_topic_closed,omitempty"`
}
type callback struct {
	ID      string  `json:"id"`
	From    user    `json:"from"`
	Message message `json:"message"`
	Data    string  `json:"data"`
}
type update struct {
	ID       int64     `json:"update_id"`
	Message  *message  `json:"message"`
	Callback *callback `json:"callback_query"`
}
type button struct {
	Text string `json:"text"`
	Data string `json:"callback_data,omitempty"`
	URL  string `json:"url,omitempty"`
}
type keyboard [][]button
type params map[string]any
type client struct {
	http     *http.Client
	endpoint string
}

var tokenFormat = regexp.MustCompile(`^[0-9]{4,20}:[a-zA-Z0-9_-]{20,128}$`)
var validName = regexp.MustCompile(`^[a-zA-Z0-9_]{3,64}$`)
var errNetwork = errors.New("network")
var errConflict = errors.New("conflict")
var errAuth = errors.New("invalid_token")
var errUnavailable = errors.New("unavailable")

func newClient(token, proxy string) (*client, error) {
	if !tokenFormat.MatchString(token) {
		return nil, errAuth
	}
	tr := http.DefaultTransport.(*http.Transport).Clone()
	if proxy != "" {
		u, err := url.Parse(proxy)
		if err != nil || u.User != nil || u.Hostname() == "" || u.RawQuery != "" || u.Fragment != "" || u.Path != "" ||
			(u.Scheme != "http" && u.Scheme != "https" && u.Scheme != "socks5") {
			return nil, errors.New("invalid_proxy")
		}
		tr.Proxy = http.ProxyURL(u)
	}
	return &client{http: &http.Client{Transport: tr, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }},
		endpoint: "https://api.telegram.org/bot" + token + "/"}, nil
}

// A transport error can contain the entire request URL including the bot token.
// Only fixed diagnostic codes may leave this boundary.
func (c *client) call(ctx context.Context, method string, p params, out any) error {
	data, err := json.Marshal(p)
	if err != nil {
		return errUnavailable
	}
	timeout := 12 * time.Second
	if method == "getUpdates" {
		timeout = 38 * time.Second
	}
	ctx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()
	for {
		req, err := http.NewRequestWithContext(ctx, http.MethodPost, c.endpoint+method, bytes.NewReader(data))
		if err != nil {
			return errNetwork
		}
		req.Header.Set("Content-Type", "application/json")
		res, err := c.http.Do(req)
		if err != nil {
			return errNetwork
		}
		var env struct {
			OK         bool            `json:"ok"`
			Result     json.RawMessage `json:"result"`
			Code       int             `json:"error_code"`
			Parameters struct {
				Retry int `json:"retry_after"`
			} `json:"parameters"`
		}
		err = json.NewDecoder(io.LimitReader(res.Body, 4<<20)).Decode(&env)
		res.Body.Close()
		if err != nil {
			return errNetwork
		}
		if env.OK && res.StatusCode == 200 {
			if out != nil && json.Unmarshal(env.Result, out) != nil {
				return errUnavailable
			}
			return nil
		}
		switch env.Code {
		case 401, 404:
			return errAuth
		case 409:
			return errConflict
		case 429:
			delay := max(1, min(60, env.Parameters.Retry))
			select {
			case <-ctx.Done():
				return errors.New("rate_limit")
			case <-time.After(time.Duration(delay) * time.Second):
			}
		default:
			return errUnavailable
		}
	}
}

func (c *client) identity(ctx context.Context) (user, error) {
	var me user
	if err := c.call(ctx, "getMe", params{}, &me); err != nil {
		return me, err
	}
	if me.ID <= 0 || !me.Bot || !validName.MatchString(me.Username) {
		return me, errAuth
	}
	return me, nil
}

func (c *client) probe(ctx context.Context) (user, error) {
	me, err := c.identity(ctx)
	if err != nil {
		return me, err
	}
	var hook struct {
		URL string `json:"url"`
	}
	if err := c.call(ctx, "getWebhookInfo", params{}, &hook); err != nil {
		return me, err
	}
	if hook.URL != "" {
		return me, errors.New("webhook")
	}
	return me, nil
}

type topicCheck struct {
	enabled, sidebar bool
	problem          string
}

// Change only the two private topic settings on the verified dedicated bot.
// Read them back independently, including after ambiguous transport errors.
func (c *client) enableTopics(ctx context.Context, botID int64) topicCheck {
	ctx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	me, err := c.identity(ctx)
	if err != nil {
		return topicCheck{problem: "network"}
	}
	if me.ID != botID {
		return topicCheck{problem: "rejected"}
	}
	if me.Topics && me.Sidebar {
		return topicCheck{enabled: true, sidebar: true}
	}
	setErr := c.call(ctx, "setMySettings", params{"has_topics_enabled": true, "has_topic_sidebar": true}, nil)
	me, err = c.identity(ctx)
	if err != nil {
		return topicCheck{problem: "network"}
	}
	if me.ID != botID {
		return topicCheck{problem: "rejected"}
	}
	if me.Topics {
		if !me.Sidebar {
			return topicCheck{enabled: true, problem: "sidebar"}
		}
		return topicCheck{enabled: true, sidebar: true}
	}
	switch setErr {
	case errAuth:
		return topicCheck{problem: "unsupported"}
	case errNetwork:
		return topicCheck{problem: "network"}
	default:
		return topicCheck{problem: "rejected"}
	}
}

// Account names are untrusted display text. Keep direction controls and
// line breaks out of the adjacent numeric identifier.
func (u user) displayName() string {
	name := strings.Map(func(r rune) rune {
		switch {
		case r == '\u061c', r == '\u200e', r == '\u200f', r >= '\u202a' && r <= '\u202e', r >= '\u2066' && r <= '\u2069':
			return -1
		case r < ' ' || r == '\u007f':
			return ' '
		}
		return r
	}, u.FirstName+" "+u.LastName)
	name = short(name, 48)
	if validName.MatchString(u.Username) {
		return strings.TrimSpace(name + " @" + u.Username)
	}
	return name
}

var sensitive = regexp.MustCompile(`(?i)(?:[0-9]{4,20}:[\w-]{20,}|(?:sk-|gh[pousr]_|github_pat_|AKIA)[\w-]{8,}|(?:token|secret|password|api[-_]?key|authorization|bearer|密码|令牌|密钥)["']*[\s:=]+[^\n]+|[a-z]+://[^/\s]+:[^/\s]+@)`)
var pem = regexp.MustCompile(`(?s)-----BEGIN [^-]*PRIVATE KEY-----.*?(?:-----END [^-]*PRIVATE KEY-----|$)`)

func clean(s string) string {
	return sensitive.ReplaceAllString(pem.ReplaceAllString(s, "[redacted]"), "[redacted]")
}
func short(s string, n int) string {
	r := []rune(strings.Join(strings.Fields(clean(s)), " "))
	if len(r) > n {
		return string(r[:n]) + "…"
	}
	return string(r)
}
func topicURL(name string, thread int64) string {
	return fmt.Sprintf("https://t.me/%s/%d", name, thread)
}
