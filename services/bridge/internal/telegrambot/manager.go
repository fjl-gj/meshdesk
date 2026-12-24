package telegrambot

import (
	"context"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/messaging"
	"github.com/skip2/go-qrcode"
	"github.com/zalando/go-keyring"
)

const service = "MeshDesk Telegram"
const ttl = 2 * time.Minute

type Project struct {
	Dir    string `json:"dir"`
	Name   string `json:"name"`
	Access string `json:"access"`
}
type Backend interface {
	messaging.Backend
	Projects() []Project
	Access(dir string) string
	StartTelegram(*Job, string) (queued bool, err error)
}
type Settings struct {
	Level    string   `json:"level"`
	Dirs     []string `json:"dirs"`
	Topics   bool     `json:"topics"`
	Progress bool     `json:"progress"`
	Success  bool     `json:"success"`
	Failure  bool     `json:"failure"`
	Approval bool     `json:"approval"`
	English  bool     `json:"english"`
}
type Target struct{ ID, Provider, Dir string }

func target(s messaging.Session) Target { return Target{s.ID, s.ProviderID, s.Workdir} }

type persisted struct {
	Key, Device, Proxy string
	Bot                user
	Owner              int64
	Settings           Settings
	Threads            map[int64]Target
	Subscriptions      map[string]time.Time
	Offset             int64
	LastUpdate         int64
	Since              int64
}
type Status struct {
	State        string    `json:"state"`
	Bot          string    `json:"bot,omitempty"`
	TopicSupport bool      `json:"topicSupport"`
	Account      string    `json:"account,omitempty"`
	Candidate    string    `json:"candidate,omitempty"`
	Link         string    `json:"link,omitempty"`
	QR           string    `json:"qr,omitempty"`
	Expires      int64     `json:"expires,omitempty"`
	Last         int64     `json:"last,omitempty"`
	Error        string    `json:"error,omitempty"`
	Projects     []Project `json:"projects"`
	Settings     Settings  `json:"settings"`
	Volatile     bool      `json:"volatile,omitempty"`
	Revision     string    `json:"revision"`
}

// Grants are immutable snapshots. A queued turn retains the original grant,
// even if a user later reconnects, changes the account or raises its permissions.
type Grant struct {
	Context         context.Context
	device, binding string
	owner           int64
	cancel          context.CancelFunc
	level           string
}

func (g *Grant) CanChat() bool {
	return g != nil && (g.level == "chat" || g.level == "control") && g.Context.Err() == nil
}
func (g *Grant) Control() bool { return g != nil && g.level == "control" && g.Context.Err() == nil }

type grants map[string]*Grant
type connection struct {
	once   sync.Once
	ctx    context.Context
	cancel context.CancelFunc
	api    *client
}
type Manager struct {
	makeClient func(string, string) (*client, error)

	ops                                        sync.Mutex // serialize Studio lifecycle calls, independently of long polling
	mu                                         sync.Mutex // ordered updates, callback consumption and state transactions
	active                                     atomic.Pointer[connection]
	grants                                     atomic.Pointer[grants]
	backend                                    Backend
	file, device                               string
	state                                      persisted
	pending                                    user
	code, candidate, secret, problem, revision string
	until                                      time.Time
	actions                                    map[string]action
	current                                    Target
	replies                                    map[int64]Target
	lastSend                                   time.Time
	volatile                                   bool
}

func nonce() string {
	var b [18]byte
	if _, err := rand.Read(b[:]); err != nil {
		panic("no system randomness")
	}
	return base64.RawURLEncoding.EncodeToString(b[:])
}

func New(file, device string, backend Backend) *Manager {
	m := &Manager{makeClient: newClient, backend: backend, file: file, device: device, revision: nonce()}
	if file == "" {
		return m
	}
	raw, err := os.ReadFile(file)
	if os.IsNotExist(err) {
		return m
	}
	if err != nil || json.Unmarshal(raw, &m.state) != nil || !slices.Contains([]string{"notify", "view", "chat", "control"}, m.state.Settings.Level) || m.state.Key == "" || m.state.Device != device || m.state.Owner <= 0 || m.state.Bot.ID <= 0 || !validName.MatchString(m.state.Bot.Username) {
		m.state = persisted{}
		m.problem = "storage"
		return m
	}
	token, err := keyring.Get(service, m.state.Key)
	if err != nil {
		m.problem = "credentials"
		return m
	}
	c, err := newClient(token, m.state.Proxy)
	if err != nil {
		m.problem = err.Error()
		return m
	}
	if m.state.Threads == nil {
		m.state.Threads = make(map[int64]Target)
	}
	if m.state.Subscriptions == nil {
		m.state.Subscriptions = make(map[string]time.Time)
	}
	m.prepare(c)
	return m
}
func (m *Manager) save() error {
	if m.file == "" || m.volatile || m.state.Owner == 0 {
		return nil
	}
	b, err := json.Marshal(m.state)
	if err != nil {
		return err
	}
	f, err := os.CreateTemp(filepath.Dir(m.file), ".telegram-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	if _, err = f.Write(b); err == nil {
		err = f.Sync()
	}
	if e := f.Close(); err == nil {
		err = e
	}
	if err != nil {
		return err
	}
	return os.Rename(f.Name(), m.file)
}

func (m *Manager) Status() Status {
	projects := m.backend.Projects()
	m.mu.Lock()
	defer m.mu.Unlock()
	st := Status{State: "idle", Revision: m.revision, Error: m.problem, Projects: projects, Volatile: m.volatile}
	s := m.state
	st.Settings = s.Settings
	st.Settings.Dirs = slices.Clone(s.Settings.Dirs)
	st.Bot = s.Bot.Username
	st.TopicSupport = s.Bot.Topics
	if s.Owner != 0 {
		st.State = "connected"
		st.Last = s.LastUpdate
		st.Account = fmt.Sprintf("…%04d", s.Owner%10000)
		if !m.live(m.active.Load()) {
			st.State = "error"
		}
	} else if !m.until.IsZero() {
		st.State = "waiting"
		st.Expires = m.until.UnixMilli()
		if time.Now().After(m.until) {
			st.State = "expired"
		} else if m.pending.ID != 0 {
			st.State = "confirm"
			st.Account = fmt.Sprintf("@%s · %d", m.pending.Username, m.pending.ID)
			st.Candidate = m.candidate
		} else {
			st.Link = "https://t.me/" + s.Bot.Username + "?start=" + m.code
			png, _ := qrcode.Encode(st.Link, qrcode.Medium, 208)
			st.QR = "data:image/png;base64," + base64.StdEncoding.EncodeToString(png)
		}
	} else if st.Error != "" {
		st.State = "error"
	}
	return st
}

func (m *Manager) validate(s Settings) error {
	if !slices.Contains([]string{"notify", "view", "chat", "control"}, s.Level) || len(s.Dirs) == 0 || len(s.Dirs) > 512 {
		return errors.New("projects")
	}
	allowed := make(map[string]bool)
	for _, p := range m.backend.Projects() {
		allowed[p.Dir] = true
	}
	for _, dir := range s.Dirs {
		if !allowed[dir] {
			return errors.New("projects")
		}
		delete(allowed, dir)
	}
	return nil
}
func (m *Manager) Begin(ctx context.Context, token, proxy string, s Settings) error {
	m.ops.Lock()
	defer m.ops.Unlock()
	m.mu.Lock()
	busy := m.state.Key != "" || m.problem == "storage"
	m.mu.Unlock()
	if busy {
		return errors.New("busy")
	}
	if err := m.validate(s); err != nil {
		return err
	}
	token = strings.TrimSpace(token)
	c, err := m.makeClient(token, proxy)
	if err != nil {
		return err
	}
	me, err := c.probe(ctx)
	if err != nil {
		return err
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	s.Topics = s.Topics && me.Topics
	m.state = persisted{Key: nonce(), Device: m.device, Proxy: proxy, Bot: me, Settings: s, Threads: map[int64]Target{}, Subscriptions: map[string]time.Time{}}
	m.code, m.until, m.secret = nonce(), time.Now().Add(ttl), token
	m.problem = ""
	m.prepare(c)
	m.Resume()
	return nil
}
func (m *Manager) Confirm(candidate string) error {
	m.ops.Lock()
	defer m.ops.Unlock()
	m.mu.Lock()
	defer m.mu.Unlock()
	c := m.active.Load()
	if c == nil || c.ctx.Err() != nil || m.pending.ID == 0 || m.candidate != candidate || time.Now().After(m.until) {
		return errors.New("expired")
	}
	if err := m.validate(m.state.Settings); err != nil {
		return err
	}
	m.state.Owner = m.pending.ID
	m.state.Since = time.Now().Unix()
	m.volatile = m.file == "" || keyring.Set(service, m.state.Key, m.secret) != nil
	if err := m.save(); err != nil {
		_ = keyring.Delete(service, m.state.Key)
		m.state.Owner = 0
		return errors.New("storage")
	}
	m.pending = user{}
	m.code, m.candidate, m.secret = "", "", ""
	m.until = time.Time{}
	m.revision = nonce()
	m.updateGrants(c)
	go func() {
		m.mu.Lock()
		defer m.mu.Unlock()
		if m.live(c) {
			m.home(c, 0)
		}
	}()
	return nil
}

func (m *Manager) Configure(revision string, s Settings, resetTopics bool) error {
	m.ops.Lock()
	defer m.ops.Unlock()
	if err := m.validate(s); err != nil {
		return err
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	c := m.active.Load()
	if !m.live(c) || m.state.Owner == 0 || m.revision != revision {
		return errors.New("expired")
	}
	old := m.state
	s.Topics = s.Topics && old.Bot.Topics
	m.state.Settings = s
	m.state.Subscriptions = make(map[string]time.Time)
	for d, v := range old.Subscriptions {
		if slices.Contains(s.Dirs, d) && m.Capture(d) != nil {
			m.state.Subscriptions[d] = v
		}
	}
	m.state.Threads = make(map[int64]Target)
	for id, t := range old.Threads {
		if !resetTopics && slices.Contains(s.Dirs, t.Dir) && m.Capture(t.Dir) != nil {
			m.state.Threads[id] = t
		}
	}
	if m.save() != nil {
		m.state = old
		return errors.New("storage")
	}
	m.current = Target{}
	m.actions = make(map[string]action)
	m.revision = nonce()
	if resetTopics || old.Settings.Topics != s.Topics {
		if gs := m.grants.Load(); gs != nil {
			for _, g := range *gs {
				g.cancel()
			}
		}
	}
	m.updateGrants(c)
	return nil
}

// Called with mu held except at construction. Polling is never done under mu.
func (m *Manager) prepare(api *client) {
	ctx, cancel := context.WithCancel(context.Background())
	c := &connection{ctx: ctx, cancel: cancel, api: api}
	m.active.Store(c)
	m.revision = nonce()
	m.actions = make(map[string]action)
	m.replies = make(map[int64]Target)
	if m.state.Owner > 0 {
		m.updateGrants(c)
	}
}

// Resume is called after the server has installed the manager.
func (m *Manager) Resume() {
	if c := m.active.Load(); c != nil {
		c.once.Do(func() { go m.poll(c) })
	}
}
func (m *Manager) live(c *connection) bool {
	return c != nil && c == m.active.Load() && c.ctx.Err() == nil
}
func (m *Manager) updateGrants(c *connection) {
	next := make(grants)
	prev := m.grants.Load()
	for _, dir := range m.state.Settings.Dirs {
		if g := m.Capture(dir); g != nil && g.level == m.state.Settings.Level {
			next[dir] = g
			continue
		}
		ctx, cancel := context.WithCancel(c.ctx)
		next[dir] = &Grant{Context: ctx, cancel: cancel, level: m.state.Settings.Level, device: m.device, binding: m.state.Key, owner: m.state.Owner}
	}
	m.grants.Store(&next)
	if prev != nil {
		for dir, g := range *prev {
			if next[dir] != g {
				g.cancel()
			}
		}
	}
}
func (m *Manager) Capture(dir string) *Grant {
	if m != nil {
		if gs := m.grants.Load(); gs != nil {
			if g := (*gs)[dir]; g != nil && g.Context.Err() == nil {
				return g
			}
		}
	}
	return nil
}

// Revoke synchronously without acquiring the router or server lock. A later
// re-grant must never resurrect callbacks, queued work or old topic bindings.
func (m *Manager) Revoke(allowed func(string) bool) {
	if m == nil {
		return
	}
	gs := m.grants.Load()
	if gs == nil {
		return
	}
	changed := false
	for dir, g := range *gs {
		if !allowed(dir) {
			g.cancel()
			changed = true
		}
	}
	if !changed {
		return
	}
	go func() {
		m.mu.Lock()
		defer m.mu.Unlock()
		if m.grants.Load() != gs {
			return
		}
		m.current = Target{}
		m.actions = make(map[string]action)
		m.state.Settings.Dirs = slices.DeleteFunc(m.state.Settings.Dirs, func(dir string) bool { return m.Capture(dir) == nil })
		for k, t := range m.state.Threads {
			if m.Capture(t.Dir) == nil {
				delete(m.state.Threads, k)
			}
		}
		for d := range m.state.Subscriptions {
			if m.Capture(d) == nil {
				delete(m.state.Subscriptions, d)
			}
		}
		m.revision = nonce()
		if m.save() != nil {
			m.problem = "storage"
		}
	}()
}
func (m *Manager) Stop()                            { _ = m.stop(false, "") }
func (m *Manager) Disconnect(revision string) error { return m.stop(true, revision) }
func (m *Manager) stop(clear bool, revision string) error {
	m.ops.Lock()
	defer m.ops.Unlock()
	if clear {
		m.mu.Lock()
		stale := revision != m.revision
		m.mu.Unlock()
		if stale {
			return errors.New("expired")
		}
	}
	if c := m.active.Swap(nil); c != nil {
		c.cancel()
		c.api.http.CloseIdleConnections()
	}
	m.grants.Store(nil)
	m.mu.Lock()
	defer m.mu.Unlock()
	if clear && m.file != "" {
		if m.state.Owner != 0 && !m.volatile {
			err := keyring.Delete(service, m.state.Key)
			if err != nil && !errors.Is(err, keyring.ErrNotFound) {
				m.problem = "credentials"
				return errors.New("credentials")
			}
		}
		if err := os.Remove(m.file); err != nil && !os.IsNotExist(err) {
			m.problem = "storage"
			return errors.New("storage")
		}
	}
	m.state = persisted{}
	m.pending = user{}
	m.until = time.Time{}
	m.secret, m.problem, m.candidate, m.code = "", "", "", ""
	m.revision = nonce()
	m.actions, m.replies = nil, nil
	m.volatile = false
	m.current = Target{}
	return nil
}
func (m *Manager) Test(ctx context.Context) error {
	c := m.active.Load()
	if !m.live(c) {
		return errors.New("expired")
	}
	me, err := c.api.probe(ctx)
	if err != nil {
		return err
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	if !m.live(c) || me.ID != m.state.Bot.ID {
		return errAuth
	}
	if me.Topics != m.state.Bot.Topics || me.Username != m.state.Bot.Username {
		m.state.Bot = me
		if !me.Topics {
			m.state.Settings.Topics = false
			m.current = Target{}
		}
		if m.save() != nil {
			return errors.New("storage")
		}
	}
	if m.state.Owner != 0 {
		_, err = m.send(c, 0, 0, m.tr("✅ MeshDesk 连接测试成功", "✅ MeshDesk connection OK"), nil)
	}
	return err
}

func (m *Manager) poll(c *connection) {
	delay := time.Second
	for m.live(c) {
		m.mu.Lock()
		if !m.live(c) {
			m.mu.Unlock()
			return
		}
		offset := m.state.Offset
		if m.state.LastUpdate > 0 && time.Now().Unix()-m.state.LastUpdate >= 7*86400 {
			offset = 0
		}
		deadline := m.until
		m.mu.Unlock()
		ctx := c.ctx
		var release context.CancelFunc
		if !deadline.IsZero() {
			if time.Now().After(deadline) {
				return
			}
			ctx, release = context.WithDeadline(ctx, deadline)
		}
		err := m.receive(ctx, c, offset)
		if release != nil {
			release()
		}
		if err == nil {
			delay = time.Second
			continue
		}
		if !m.retry(c, err, delay) {
			return
		}
		delay = min(delay*2, 30*time.Second)
	}
}
func (m *Manager) retry(c *connection, err error, delay time.Duration) bool {
	m.mu.Lock()
	if !m.live(c) {
		m.mu.Unlock()
		return false
	}
	m.problem = err.Error()
	if err == errConflict || err == errAuth {
		c.cancel()
		m.mu.Unlock()
		return false
	}
	m.mu.Unlock()
	select {
	case <-c.ctx.Done():
		return false
	case <-time.After(delay):
		return true
	}
}
func (m *Manager) receive(ctx context.Context, c *connection, offset int64) error {
	var batch []update
	err := c.api.call(ctx, "getUpdates", params{"offset": offset, "timeout": 25, "limit": 30, "allowed_updates": []string{"message", "callback_query"}}, &batch)
	if err != nil {
		return err
	}
	m.mu.Lock()
	if m.live(c) {
		m.problem = ""
	}
	m.mu.Unlock()
	for _, u := range batch {
		if err := m.process(c, u); err != nil {
			return err
		}
	}
	return nil
}
func (m *Manager) process(c *connection, u update) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	if !m.live(c) {
		return nil
	}
	st := &m.state
	now := time.Now()
	if now.Unix()-st.LastUpdate >= 7*86400 {
		st.Offset = 0
	}
	if u.ID < st.Offset {
		return nil
	}
	off, last := st.Offset, st.LastUpdate
	st.Offset, st.LastUpdate = u.ID+1, now.Unix()
	// Commit the deduplication cursor before any side effects. Do not replay
	// uncertain executions after a crash.
	if m.save() != nil {
		st.Offset, st.LastUpdate = off, last
		return errors.New("storage")
	}
	if q := u.Callback; q != nil {
		m.click(c, q)
		return nil
	}
	msg := u.Message
	if msg == nil || msg.Date < now.Unix()-300 || msg.Date > now.Unix()+30 || msg.Date < st.Since || msg.From.Bot || msg.From.ID <= 0 || msg.From.ID != msg.Chat.ID || msg.Chat.Type != "private" || len(msg.Forward) > 0 {
		return nil
	}
	text := strings.TrimSpace(msg.Text)
	if st.Owner == 0 {
		if m.pending.ID == 0 && m.code != "" && text == "/start "+m.code && now.Before(m.until) && msg.Thread == 0 {
			m.pending = msg.From
			m.candidate = nonce()
			m.code = ""
			m.sendTo(c, msg.Chat.ID, 0, 0, m.tr("请在电脑端确认此 Telegram 账号。", "Confirm this Telegram account in Studio."), nil)
		}
		return nil
	}
	if msg.From.ID != st.Owner {
		return nil
	}
	if len(msg.Closed) > 0 {
		delete(st.Threads, msg.Thread)
		if m.save() != nil {
			m.problem = "storage"
		}
		return nil
	}
	if text != "" {
		m.route(c, msg, text)
	}
	return nil
}
func (m *Manager) tr(zh, en string) string {
	if m.state.Settings.English {
		return en
	}
	return zh
}
func number(i int64) string { return strconv.FormatInt(i, 10) }
