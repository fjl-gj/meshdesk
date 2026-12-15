package weixinbot

import (
	"context"
	"fmt"
	"log"
	"strings"
	"sync"
	"time"

	qrcode "github.com/skip2/go-qrcode"
)

const (
	qrTTL         = 120 * time.Second
	maxSeenMsgIDs = 512
)

type Manager struct {
	mu          sync.Mutex
	client      *Client
	store       *StateStore
	backend     Backend
	state       string // idle | qr_waiting | qr_scanned | connected | error
	qrStatus    string
	qrCode      string
	qrURL       string
	qrPNG       []byte
	qrExpiresAt time.Time
	lastMsgAt   time.Time
	lastErr     string
	pollCancel  context.CancelFunc
	qrCancel    context.CancelFunc
	seenOrder   []int64
	seenSet     map[int64]struct{}
	shortMap    []SessionRef
	approvalSeq int
	aprCodes    map[string]string // realApprovalID -> shortCode (e.g. A1)
	lastReply   *replyArchive
}

func NewManager(storePath string, backend Backend) *Manager {
	return &Manager{
		client:   NewClient(DefaultBaseURL),
		store:    NewStateStore(storePath),
		backend:  backend,
		state:    "idle",
		seenSet:  make(map[int64]struct{}),
		aprCodes: make(map[string]string),
	}
}

func (m *Manager) SetClient(c *Client) {
	if c != nil {
		m.mu.Lock()
		m.client = c
		m.mu.Unlock()
	}
}

func (m *Manager) StartIfPaired() {
	st := m.store.Get()
	if strings.TrimSpace(st.BotToken) == "" {
		return
	}
	m.startPollLoop()
}

func (m *Manager) Stop() {
	m.mu.Lock()
	if m.pollCancel != nil {
		m.pollCancel()
		m.pollCancel = nil
	}
	if m.qrCancel != nil {
		m.qrCancel()
		m.qrCancel = nil
	}
	m.mu.Unlock()
}

func (m *Manager) Status() StatusSnapshot {
	st := m.store.Get()
	m.mu.Lock()
	defer m.mu.Unlock()
	connected := m.state == "connected" && st.BotToken != ""
	qrURL := ""
	if (m.state == "qr_waiting" || m.state == "qr_scanned") && time.Now().Before(m.qrExpiresAt) {
		qrURL = m.qrURL
	}
	return StatusSnapshot{
		State:          m.state,
		Connected:      connected,
		BotIDMasked:    maskID(st.ILinkBotID),
		OwnerMasked:    maskID(st.OwnerUserID),
		ActiveSession:  st.ActiveSessionID,
		ActiveProvider: st.ActiveProvider,
		ActiveTitle:    st.ActiveTitle,
		QRStatus:       m.qrStatus,
		QRURL:          qrURL,
		QRExpiresAt:    formatTimeISO(m.qrExpiresAt),
		ConnectedAt:    formatTimeISO(st.ConnectedAt),
		LastMessageAt:  formatTimeISO(m.lastMsgAt),
		LastError:      m.lastErr,
	}
}

func (m *Manager) QRPNG() ([]byte, bool) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if len(m.qrPNG) == 0 || time.Now().After(m.qrExpiresAt) {
		return nil, false
	}
	out := make([]byte, len(m.qrPNG))
	copy(out, m.qrPNG)
	return out, true
}

func (m *Manager) StartQRLogin() (StatusSnapshot, error) {
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	qr, err := m.client.FetchQRCode(ctx)
	if err != nil {
		m.mu.Lock()
		m.lastErr = err.Error()
		m.mu.Unlock()
		return m.Status(), err
	}
	pngBytes, err := qrcode.Encode(qr.QRCodeImgContent, qrcode.Medium, 280)
	if err != nil {
		return m.Status(), err
	}
	m.mu.Lock()
	if m.qrCancel != nil {
		m.qrCancel()
	}
	qctx, qcancel := context.WithCancel(context.Background())
	m.qrCancel = qcancel
	m.qrCode = qr.QRCode
	m.qrURL = qr.QRCodeImgContent
	m.qrPNG = pngBytes
	m.qrExpiresAt = time.Now().Add(qrTTL)
	m.qrStatus = "wait"
	m.state = "qr_waiting"
	m.lastErr = ""
	m.mu.Unlock()

	go m.qrPollLoop(qctx, qr.QRCode)
	return m.Status(), nil
}

func (m *Manager) qrPollLoop(ctx context.Context, code string) {
	for ctx.Err() == nil {
		st, err := m.client.PollQRStatus(ctx, code)
		if err != nil {
			if ctx.Err() != nil {
				return
			}
			time.Sleep(1500 * time.Millisecond)
			continue
		}
		switch st.Status {
		case "wait":
			m.mu.Lock()
			m.qrStatus = "wait"
			m.mu.Unlock()
		case "scaned":
			m.mu.Lock()
			m.qrStatus = "scaned"
			m.state = "qr_scanned"
			m.mu.Unlock()
		case "expired":
			m.mu.Lock()
			m.qrStatus = "expired"
			m.state = "idle"
			m.qrPNG = nil
			m.mu.Unlock()
			return
		case "confirmed":
			if strings.TrimSpace(st.BotToken) == "" {
				time.Sleep(time.Second)
				continue
			}
			_ = m.store.Save(PersistedState{
				BotToken:    st.BotToken,
				ILinkBotID:  st.ILinkBotID,
				OwnerUserID: st.ILinkUserID,
				BaseURL:     normalizeBaseURL(st.BaseURL),
				ConnectedAt: time.Now(),
			})
			m.mu.Lock()
			m.qrStatus = "confirmed"
			m.qrPNG = nil
			m.lastErr = ""
			m.mu.Unlock()
			m.startPollLoop()
			if m.backend != nil {
				m.backend.EmitEvent("weixin_connected", "", maskID(st.ILinkUserID))
			}
			return
		}
		time.Sleep(time.Second)
	}
}

func (m *Manager) startPollLoop() {
	m.mu.Lock()
	if m.pollCancel != nil {
		m.pollCancel()
	}
	ctx, cancel := context.WithCancel(context.Background())
	m.pollCancel = cancel
	m.state = "connected"
	m.lastErr = ""
	m.mu.Unlock()
	go m.pollLoop(ctx)
}

func (m *Manager) pollLoop(ctx context.Context) {
	backoff := time.Second
	for ctx.Err() == nil {
		st := m.store.Get()
		if strings.TrimSpace(st.BotToken) == "" {
			return
		}
		up, err := m.client.GetUpdates(ctx, st.BaseURL, st.BotToken, st.UpdatesBuf)
		if err != nil {
			if ctx.Err() != nil {
				return
			}
			log.Printf("[weixinbot] getupdates error: %v", err)
			m.mu.Lock()
			m.lastErr = err.Error()
			m.mu.Unlock()
			select {
			case <-ctx.Done():
				return
			case <-time.After(backoff):
			}
			if backoff < 30*time.Second {
				backoff *= 2
			}
			continue
		}
		backoff = time.Second
		m.mu.Lock()
		m.state = "connected"
		m.lastErr = ""
		m.mu.Unlock()
		if up.GetUpdatesBuf != "" && up.GetUpdatesBuf != st.UpdatesBuf {
			_ = m.store.Update(func(s *PersistedState) { s.UpdatesBuf = up.GetUpdatesBuf })
		}
		for _, msg := range up.Msgs {
			go m.handleInboundMessage(ctx, msg)
		}
	}
}

func (m *Manager) Disconnect() error {
	m.Stop()
	_ = m.store.Clear()
	m.mu.Lock()
	m.state = "idle"
	m.qrStatus = ""
	m.qrCode = ""
	m.qrURL = ""
	m.qrPNG = nil
	m.lastErr = ""
	m.shortMap = nil
	m.mu.Unlock()
	if m.backend != nil {
		m.backend.EmitEvent("weixin_disconnected", "", "")
	}
	return nil
}

// NotifyApproval pushes a pending approval alert to WeChat using the latest context_token.
func (m *Manager) NotifyApproval(a ApprovalRef) {
	st := m.store.Get()
	if st.BotToken == "" || st.OwnerUserID == "" || st.LastContextToken == "" {
		return
	}
	code := m.assignApprovalCode(a.ID)
	msg := fmt.Sprintf("⚠️ [审批 #%s] %s · %s\n原因：%s\n指令：%s\n回复「y %s」放行 或「n %s」拒绝（仅 1 条待批时可直接回 y / n）",
		code, m.deviceTag(), a.ProviderID, a.Reason, truncateRunes(a.Command, 220), code, code)
	ctx, cancel := context.WithTimeout(context.Background(), 12*time.Second)
	defer cancel()
	_ = m.client.SendTextSplit(ctx, st.BaseURL, st.BotToken, st.OwnerUserID, st.LastContextToken, msg)
}
