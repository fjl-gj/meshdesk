package weixinbot

import (
	"context"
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
	inboundMu   sync.Mutex // order command acknowledgements without blocking local revocation
	version     uint64
	numbers     map[string]int
	selection   *SessionRef // staged until the whole confirmation has been delivered
	routeMu     sync.Mutex  // serializes commands, binding transitions and cursor commits
	sendMu      sync.Mutex
	binding     context.Context
	qrSeq       uint64
	page        int
	listMode    bool
	allRefs     []SessionRef
	replies     map[string]*replyArchive
	replyID     string
	suspended   bool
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
	aprCodes    map[string]*approvalCode // keyed by Bridge approval ID, protected by routeMu
	lastReply   *replyArchive
}

func NewManager(storePath string, backend Backend) *Manager {
	return &Manager{
		replies:  make(map[string]*replyArchive),
		client:   NewClient(DefaultBaseURL),
		store:    NewStateStore(storePath),
		backend:  backend,
		state:    "idle",
		seenSet:  make(map[int64]struct{}),
		aprCodes: make(map[string]*approvalCode),
	}
}

func (m *Manager) SetClient(c *Client) {
	if c != nil {
		m.mu.Lock()
		m.client = c
		m.mu.Unlock()
	}
}

func (m *Manager) currentClient() *Client {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.client
}

// RefreshAccess discards old number mappings and archives. A previously
// revoked subscription must not silently resume when a project is re-added.
func (m *Manager) RefreshAccess(canRead func(string) bool) {
	m.routeMu.Lock()
	defer m.routeMu.Unlock()
	m.mu.Lock()
	m.version++
	m.shortMap, m.allRefs = nil, nil
	m.page, m.listMode = 0, false
	m.lastReply, m.replyID = nil, ""
	clear(m.replies)
	clear(m.aprCodes)
	m.mu.Unlock()
	st := m.store.Get()
	if st.ActiveSessionID != "" && !canRead(st.ActiveWorkdir) {
		m.clearTarget()
	}
	var keep []string
	for _, dir := range st.Subscriptions {
		if canRead(dir) {
			keep = append(keep, dir)
		}
	}
	if len(keep) != len(st.Subscriptions) {
		_ = m.store.Update(func(st *PersistedState) { st.Subscriptions = keep })
	}
}

func (m *Manager) StartIfPaired() {
	st := m.store.Get()
	if strings.TrimSpace(st.BotToken) == "" || strings.TrimSpace(st.OwnerUserID) == "" {
		return
	}
	m.routeMu.Lock()
	defer m.routeMu.Unlock()
	m.startPollLoop()
}

func (m *Manager) Stop() {
	m.routeMu.Lock()
	defer m.routeMu.Unlock()
	m.stopLocked()
}
func (m *Manager) stopLocked() {
	m.qrSeq++

	m.mu.Lock()
	if m.pollCancel != nil {
		m.pollCancel()
		m.pollCancel = nil
	}
	if m.qrCancel != nil {
		m.qrCancel()
		m.qrCancel = nil
	}
	m.binding = nil
	m.resetLocked()
	m.mu.Unlock()
}
func (m *Manager) resetLocked() {
	m.version++
	m.numbers = nil
	m.state = "idle"
	m.qrStatus = ""
	m.qrCode = ""
	m.qrURL = ""
	m.qrPNG = nil
	m.qrExpiresAt = time.Time{}
	m.lastMsgAt = time.Time{}
	m.lastErr = ""
	m.shortMap = nil
	m.allRefs = nil
	m.listMode = false
	m.page = 0
	m.lastReply = nil
	m.replyID = ""
	m.replies = make(map[string]*replyArchive)
	clear(m.aprCodes)
	m.seenOrder = nil
	m.seenSet = make(map[int64]struct{})
	m.suspended = false
}

func (m *Manager) Status() StatusSnapshot {
	m.routeMu.Lock()
	defer m.routeMu.Unlock()
	return m.statusLocked()
}
func (m *Manager) statusLocked() StatusSnapshot {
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
	m.routeMu.Lock()
	m.qrSeq++
	seq := m.qrSeq
	m.mu.Lock()
	if m.qrCancel != nil {
		m.qrCancel()
	}
	ctx, cancel := context.WithTimeout(context.Background(), qrTTL)
	m.qrCancel = cancel
	m.qrPNG = nil
	m.qrURL = ""
	client := m.client
	m.mu.Unlock()
	m.routeMu.Unlock()
	fetch, done := context.WithTimeout(ctx, 15*time.Second)
	qr, err := client.FetchQRCode(fetch)
	done()
	var png []byte
	if err == nil {
		png, err = qrcode.Encode(qr.QRCodeImgContent, qrcode.Medium, 280)
	}
	m.routeMu.Lock()
	defer m.routeMu.Unlock()
	if seq != m.qrSeq {
		cancel()
		return m.statusLocked(), context.Canceled
	}
	if err != nil {
		cancel()
		m.qrFailed("error", "无法获取二维码，请重试")
		return m.statusLocked(), err
	}
	m.mu.Lock()
	m.qrCode, m.qrURL, m.qrPNG = qr.QRCode, qr.QRCodeImgContent, png
	m.qrExpiresAt, _ = ctx.Deadline()
	m.qrStatus, m.state, m.lastErr = "wait", "qr_waiting", ""
	m.mu.Unlock()
	go m.qrPollLoop(ctx, seq, qr.QRCode, client)
	return m.statusLocked(), nil
}
func (m *Manager) qrFailed(status, msg string) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.state = "idle"
	if m.binding != nil {
		m.state = "connected"
	}
	m.qrStatus = status
	m.lastErr = msg
	m.qrPNG = nil
	m.qrURL = ""
}
func (m *Manager) qrPollLoop(ctx context.Context, seq uint64, code string, c *Client) {
	for {
		st, err := c.PollQRStatus(ctx, code)
		m.routeMu.Lock()
		if seq != m.qrSeq {
			m.routeMu.Unlock()
			return
		}
		if ctx.Err() != nil || st.Status == "expired" {
			m.qrFailed("expired", "二维码已过期")
			m.routeMu.Unlock()
			return
		}
		if err == nil {
			switch st.Status {
			case "scaned", "scanned":
				m.mu.Lock()
				m.qrStatus = "scaned"
				m.state = "qr_scanned"
				m.mu.Unlock()
			case "confirmed":
				if strings.TrimSpace(st.BotToken) == "" || strings.TrimSpace(st.ILinkUserID) == "" {
					m.qrFailed("error", "未确认微信身份，请重新扫码")
					m.routeMu.Unlock()
					return
				}
				err = m.store.Save(PersistedState{BotToken: st.BotToken, ILinkBotID: st.ILinkBotID, OwnerUserID: strings.TrimSpace(st.ILinkUserID), BaseURL: normalizeBaseURL(st.BaseURL), ConnectedAt: time.Now()})
				if err != nil {
					m.qrFailed("error", "保存授权失败")
					m.routeMu.Unlock()
					return
				}
				m.stopLocked()
				m.startPollLoop()
				m.routeMu.Unlock()
				if m.backend != nil {
					m.backend.EmitEvent("weixin_connected", "", maskID(st.ILinkUserID))
				}
				return
			}
		}
		m.routeMu.Unlock()
		select {
		case <-ctx.Done():
		case <-time.After(time.Second):
		}
	}
}
func (m *Manager) startPollLoop() {
	m.mu.Lock()
	if m.pollCancel != nil {
		m.pollCancel()
	}
	ctx, cancel := context.WithCancel(context.Background())
	m.binding = ctx
	clear(m.aprCodes)
	st := m.store.Get()
	for _, id := range st.RecentIDs {
		m.seenSet[id] = struct{}{}
	}
	m.seenOrder = append([]int64(nil), st.RecentIDs...)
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
		up, err := m.currentClient().GetUpdates(ctx, st.BaseURL, st.BotToken, st.UpdatesBuf)
		if err != nil {
			if ctx.Err() != nil {
				return
			}
			log.Printf("[weixinbot] getupdates error: %v", err)
			m.mu.Lock()
			if ctx.Err() != nil {
				m.mu.Unlock()
				return
			}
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
		for _, msg := range up.Msgs {
			if ctx.Err() != nil {
				return
			}
			m.handleInboundMessage(ctx, msg)
		}
		m.routeMu.Lock()
		if ctx.Err() != nil {
			m.routeMu.Unlock()
			return
		}
		if up.GetUpdatesBuf != "" && up.GetUpdatesBuf != st.UpdatesBuf {
			if err := m.store.Update(func(s *PersistedState) { s.UpdatesBuf = up.GetUpdatesBuf }); err != nil {
				log.Print("[weixinbot] cursor save failed")
			}
		}
		m.routeMu.Unlock()
	}
}
func (m *Manager) Disconnect() error {
	m.routeMu.Lock()
	m.stopLocked()
	err := m.store.Clear()
	m.routeMu.Unlock()
	if m.backend != nil {
		m.backend.EmitEvent("weixin_disconnected", "", "")
	}
	return err
}
