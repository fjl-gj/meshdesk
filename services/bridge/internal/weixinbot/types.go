package weixinbot

import (
	"context"
	"time"
)

const DefaultBaseURL = "https://ilinkai.weixin.qq.com"

type QRCodeResp struct {
	Ret              int    `json:"ret"`
	QRCode           string `json:"qrcode"`
	QRCodeImgContent string `json:"qrcode_img_content"`
}

type QRStatusResp struct {
	Status      string `json:"status"` // wait | scaned | confirmed | expired
	BotToken    string `json:"bot_token"`
	ILinkBotID  string `json:"ilink_bot_id"`
	ILinkUserID string `json:"ilink_user_id"`
	BaseURL     string `json:"baseurl"`
}

type UpdatesResp struct {
	Ret           int          `json:"ret"`
	ErrCode       int          `json:"errcode"`
	ErrMsg        string       `json:"errmsg"`
	GetUpdatesBuf string       `json:"get_updates_buf"`
	Msgs          []InboundMsg `json:"msgs"`
}

type InboundMsg struct {
	MessageID    int64     `json:"message_id"`
	FromUserID   string    `json:"from_user_id"`
	ToUserID     string    `json:"to_user_id"`
	MessageType  int       `json:"message_type"` // 1=user, 2=bot
	ContextToken string    `json:"context_token"`
	ItemList     []MsgItem `json:"item_list"`
}

type MsgItem struct {
	Type     int       `json:"type"` // 1=text
	TextItem *TextItem `json:"text_item,omitempty"`
}

type TextItem struct {
	Text string `json:"text"`
}

// SessionRef is a lightweight projection of a Bridge session for WeChat routing.
type SessionRef struct {
	Access, Outcome string
	Queue           int
	Pending         bool
	UpdatedAt       time.Time
	ID              string
	ProviderID      string
	ProviderLbl     string
	ProjectName     string
	Workdir         string
	Title           string
	OriginForm      string
	CanChat         bool
	Running         bool
}

// ApprovalRef is a lightweight projection of a pending Bridge approval.
type ApprovalRef struct {
	Project    string
	ID         string
	ShortCode  string // e.g. A1, A2
	SessionID  string
	ProviderID string
	Title      string
	Reason     string
	Command    string
	RiskLevel  string
}

// StatusSnapshot is exposed to the Studio UI (/local/weixin/status).
type StatusSnapshot struct {
	State          string `json:"state"` // idle | qr_waiting | qr_scanned | connected | error
	Connected      bool   `json:"connected"`
	BotIDMasked    string `json:"botIdMasked,omitempty"`
	OwnerMasked    string `json:"ownerMasked,omitempty"`
	ActiveSession  string `json:"activeSession,omitempty"`
	ActiveProvider string `json:"activeProvider,omitempty"`
	ActiveTitle    string `json:"activeTitle,omitempty"`
	QRStatus       string `json:"qrStatus,omitempty"`
	QRURL          string `json:"qrUrl,omitempty"`
	QRExpiresAt    string `json:"qrExpiresAt,omitempty"`
	ConnectedAt    string `json:"connectedAt,omitempty"`
	LastMessageAt  string `json:"lastMessageAt,omitempty"`
	LastError      string `json:"lastError,omitempty"`
}

// LiveBackend starts work without blocking command routing or approvals.
type LiveBackend interface {
	ResolveSession(string) (SessionRef, bool)
	StartTurn(context.Context, SessionRef, string) (bool, error)
	History(SessionRef, int, bool) (string, error)
}

// Backend decouples weixinbot from internal/server concrete types.
type Backend interface {
	DeviceName() string
	ListSessions() []SessionRef
	ListProviders() []string
	CreateSession(providerID, workdir, title string) (SessionRef, error)
	StopSession(sessionID string) bool
	ListApprovals() []ApprovalRef
	DecideApproval(id string, approve bool) (ApprovalRef, bool)
	EmitEvent(eventType, sessionID, title string)
}

func maskID(s string) string {
	if len(s) <= 8 {
		if s == "" {
			return ""
		}
		return "***"
	}
	return s[:4] + "..." + s[len(s)-4:]
}

func formatTimeISO(t time.Time) string {
	if t.IsZero() {
		return ""
	}
	return t.UTC().Format(time.RFC3339)
}
