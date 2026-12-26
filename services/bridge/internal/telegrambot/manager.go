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
	FollowStudio bool     `json:"followStudio,omitempty"`
	Level        string   `json:"level"`
	Dirs         []string `json:"dirs"`
	Topics       bool     `json:"topics"`
	Progress     bool     `json:"progress"`
	Success      bool     `json:"success"`
	Failure      bool     `json:"failure"`
	Approval     bool     `json:"approval"`
	Language     string   `json:"language"`
}
type Target struct{ ID, Provider, Dir, OriginForm string }

func target(s messaging.Session) Target {
	return Target{ID: s.ID, Provider: s.ProviderID, Dir: s.Workdir, OriginForm: s.OriginForm}
}

type persisted struct {
	Receipts           []*receipt       `json:",omitempty"`
	Overflow           *receiptOverflow `json:",omitempty"`
	Results            []*resultNotice  `json:",omitempty"`
	Key, Device, Proxy string
	Bot                user
	Owner              int64
	OwnerName          string `json:",omitempty"`
	StudioLanguage     string `json:",omitempty"`
	TopicFallback      bool   `json:",omitempty"`
	TopicError         string `json:",omitempty"`
	Settings           Settings
	Threads            map[int64]Target
	Paused             map[int64]bool `json:",omitempty"`
	Subscriptions      map[string]time.Time
	Offset             int64
	LastUpdate         int64
	Since              int64
}
type Status struct {
	State         string    `json:"state"`
	Bot           string    `json:"bot,omitempty"`
	TopicSupport  bool      `json:"topicSupport"`
	TopicSidebar  bool      `json:"topicSidebar"`
	TopicError    string    `json:"topicError,omitempty"`
	TopicFallback bool      `json:"topicFallback,omitempty"`
	Account       string    `json:"account,omitempty"`
	Candidate     string    `json:"candidate,omitempty"`
	Link          string    `json:"link,omitempty"`
	QR            string    `json:"qr,omitempty"`
	Expires       int64     `json:"expires,omitempty"`
	Last          int64     `json:"last,omitempty"`
	Error         string    `json:"error,omitempty"`
	Projects      []Project `json:"projects"`
	Settings      Settings  `json:"settings"`
	Volatile      bool      `json:"volatile,omitempty"`
	Revision      string    `json:"revision"`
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
	route, wire sync.Mutex
	once        sync.Once
	ctx         context.Context
	cancel      context.CancelFunc
	api         *client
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
	tags                                       map[string]Target
	current                                    Target
	replies                                    map[int64]Target
	lastSend                                   time.Time
	volatile                                   bool
	routingDirty                               bool // cursor or route revocation awaiting a durable write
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
	// The former "english" checkbox also stored the UI default. Old
	// bindings therefore follow Studio until an explicit override is chosen.
	if m.state.Settings.Language == "" {
		m.state.Settings.Language = "auto"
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
	if err := os.Rename(f.Name(), m.file); err != nil {
		return err
	}
	m.routingDirty = false
	return nil
}

func (m *Manager) Status() Status {
	m.mu.Lock()
	defer m.mu.Unlock()
	projects := m.backend.Projects()
	m.syncStudioLocked(projects)
	st := Status{State: "idle", Revision: m.revision, Error: m.problem, Projects: projects, Volatile: m.volatile}
	s := m.state
	st.Settings = s.Settings
	st.Settings.Dirs = slices.Clone(s.Settings.Dirs)
	st.Bot = s.Bot.Username
	st.TopicSupport = s.Bot.Topics
	st.TopicSidebar = s.Bot.Topics && s.Bot.Sidebar
	st.TopicError = s.TopicError
	st.TopicFallback = s.TopicFallback
	if s.Owner != 0 {
		st.State = "connected"
		st.Last = s.LastUpdate
		st.Account = accountLabel(s.OwnerName, fmt.Sprintf("…%04d", s.Owner%10000))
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
			st.Account = accountLabel(m.pending.displayName(), number(m.pending.ID))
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

func accountLabel(name, id string) string {
	if name == "" {
		return "Telegram ID " + id
	}
	return name + " · ID " + id
}

// Language changes are presentation only. They must not invalidate a
// candidate, a Studio revision, a selection, a callback or a running grant.
func (m *Manager) SetStudioLanguage(lang string) error {
	if lang != "zh" && lang != "en" {
		return errors.New("language")
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	prev := m.state.StudioLanguage
	if prev == lang {
		return nil
	}
	m.state.StudioLanguage = lang
	if m.save() != nil {
		m.state.StudioLanguage = prev
		return errors.New("storage")
	}
	return nil
}

func studioDirs(projects []Project) []string {
	dirs := make([]string, 0, len(projects))
	for _, p := range projects {
		if p.Dir != "" && (p.Access == "view" || p.Access == "chat" || p.Access == "control") {
			dirs = append(dirs, p.Dir)
		}
	}
	slices.Sort(dirs)
	return slices.Compact(dirs)
}

// Reconcile under mu, only for an opted-in binding. Keep working sessions
// and grants stable when unrelated projects appear. A cancelled generation
// cannot transfer its topics or subscriptions to a new grant.
func (m *Manager) syncStudioLocked(projects []Project) {
	c := m.active.Load()
	if !m.state.Settings.FollowStudio || m.state.Owner == 0 || !m.live(c) {
		return
	}
	dirs := studioDirs(projects)
	if slices.Equal(dirs, m.state.Settings.Dirs) && !slices.ContainsFunc(dirs, func(dir string) bool { return m.Capture(dir) == nil }) {
		return
	}
	keep := func(dir string) bool {
		_, found := slices.BinarySearch(dirs, dir)
		return found && m.Capture(dir) != nil
	}
	for id, t := range m.state.Threads {
		if !keep(t.Dir) {
			delete(m.state.Threads, id)
			delete(m.state.Paused, id)
		}
	}
	for d := range m.state.Subscriptions {
		if !keep(d) {
			delete(m.state.Subscriptions, d)
		}
	}
	for id, t := range m.replies {
		if !keep(t.Dir) {
			delete(m.replies, id)
		}
	}
	if !keep(m.current.Dir) {
		m.current = Target{}
	}
	m.actions = make(map[string]action)
	m.revision = nonce()
	m.state.Settings.Dirs = dirs
	m.pruneResultsLocked()
	m.updateGrants(c)
	if m.save() != nil {
		m.problem = "storage"
	}
}

func (m *Manager) validate(s *Settings) error {
	if !slices.Contains([]string{"", "auto", "en", "zh"}, s.Language) {
		return errors.New("language")
	}
	if !slices.Contains([]string{"notify", "view", "chat", "control"}, s.Level) || (!s.FollowStudio && (len(s.Dirs) == 0 || len(s.Dirs) > 512)) {
		return errors.New("projects")
	}
	if s.FollowStudio {
		s.Dirs = studioDirs(m.backend.Projects())
		return nil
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
	if err := m.validate(&s); err != nil {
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
	if s.Language == "" {
		s.Language = "auto"
	}
	m.state = persisted{StudioLanguage: m.state.StudioLanguage, Key: nonce(), Device: m.device, Proxy: proxy, Bot: me, Settings: s, Threads: map[int64]Target{}, Subscriptions: map[string]time.Time{}}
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
	if err := m.validate(&m.state.Settings); err != nil {
		return err
	}
	if m.state.Settings.Topics {
		check, err := m.enableTopicsLocked(c)
		if err != nil {
			return err
		}
		if time.Now().After(m.until) {
			return errors.New("expired")
		}
		if err := m.validate(&m.state.Settings); err != nil {
			return err
		}
		m.state.Bot.Topics, m.state.Bot.Sidebar = check.enabled, check.sidebar
		m.state.TopicError = check.problem
		m.state.Settings.Topics = check.enabled
		m.state.TopicFallback = !check.enabled
	}
	m.state.OwnerName = m.pending.displayName()
	m.state.Owner = m.pending.ID
	m.state.Since = time.Now().Unix()
	m.volatile = m.file == "" || keyring.Set(service, m.state.Key, m.secret) != nil
	if err := m.save(); err != nil {
		_ = keyring.Delete(service, m.state.Key)
		m.state.Owner = 0
		m.state.OwnerName = ""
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

// Caller holds ops and mu. Let polling, revocations and Studio language
// updates proceed while Telegram verifies the setting.
func (m *Manager) enableTopicsLocked(c *connection) (topicCheck, error) {
	revision, id := m.revision, m.state.Bot.ID
	m.mu.Unlock()
	enabled := c.api.enableTopics(c.ctx, id)
	m.mu.Lock()
	if !m.live(c) || revision != m.revision || m.state.Bot.ID != id {
		return topicCheck{}, errors.New("expired")
	}
	return enabled, nil
}

func (m *Manager) Configure(revision string, s Settings, resetTopics bool) error {
	m.ops.Lock()
	defer m.ops.Unlock()
	if err := m.validate(&s); err != nil {
		return err
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	c := m.active.Load()
	if !m.live(c) || m.state.Owner == 0 || m.revision != revision {
		return errors.New("expired")
	}
	if s.Language == "" {
		s.Language = "auto"
	}
	enabling := s.Topics && (!m.state.Settings.Topics || !m.state.Bot.Sidebar)
	var check topicCheck
	if enabling {
		var err error
		check, err = m.enableTopicsLocked(c)
		if err != nil {
			return err
		}
		if err := m.validate(&s); err != nil {
			return err
		}
		if !check.enabled && check.problem == "network" && m.state.Settings.Topics {
			// A failed sidebar probe must not retire working topics.
			check.enabled = true
		}
		s.Topics = check.enabled
	}
	old := m.state
	if enabling {
		m.state.Bot.Topics = s.Topics
		m.state.Bot.Sidebar = check.sidebar
		m.state.TopicError = check.problem
		m.state.TopicFallback = !s.Topics
	} else if !s.Topics {
		m.state.TopicFallback = false
		m.state.TopicError = ""
	}
	m.state.Settings = s
	modeChanged := resetTopics || old.Settings.Topics != s.Topics
	if !modeChanged && s.Level == old.Settings.Level && slices.Equal(s.Dirs, old.Settings.Dirs) {
		if m.save() != nil {
			m.state = old
			return errors.New("storage")
		}
		m.revision = nonce()
		return nil
	}
	m.state.Subscriptions = make(map[string]time.Time)
	for d, v := range old.Subscriptions {
		if slices.Contains(s.Dirs, d) && m.Capture(d) != nil {
			m.state.Subscriptions[d] = v
		}
	}
	m.state.Threads = make(map[int64]Target)
	m.state.Paused = make(map[int64]bool)
	m.state.Results = slices.Clone(old.Results)
	if modeChanged || old.Settings.Level != s.Level {
		m.state.Results = nil
	}
	for id, t := range old.Threads {
		if !resetTopics && slices.Contains(s.Dirs, t.Dir) && m.Capture(t.Dir) != nil {
			m.state.Threads[id] = t
			if old.Paused[id] {
				m.state.Paused[id] = true
			}
		}
	}
	m.pruneResultsLocked()
	if m.save() != nil {
		m.state = old
		return errors.New("storage")
	}
	m.resetRouting(c, modeChanged)
	return nil
}

func (m *Manager) resetRouting(c *connection, modeChanged bool) {
	m.current = Target{}
	m.actions = make(map[string]action)
	m.revision = nonce()
	if modeChanged {
		clear(m.replies)
		m.state.Results = nil
		if gs := m.grants.Load(); gs != nil {
			for _, g := range *gs {
				g.cancel()
			}
		}
	}
	m.updateGrants(c)
}

// Called with mu held except at construction. Polling is never done under mu.
func (m *Manager) prepare(api *client) {
	ctx, cancel := context.WithCancel(context.Background())
	c := &connection{ctx: ctx, cancel: cancel, api: api}
	m.active.Store(c)
	m.revision = nonce()
	m.actions = make(map[string]action)
	m.tags = make(map[string]Target)
	m.replies = make(map[int64]Target)
	if m.state.Owner > 0 {
		m.updateGrants(c)
		if m.state.Settings.FollowStudio {
			m.syncStudioLocked(m.backend.Projects())
		}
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
				delete(m.state.Paused, k)
			}
		}
		for d := range m.state.Subscriptions {
			if m.Capture(d) == nil {
				delete(m.state.Subscriptions, d)
			}
		}
		m.pruneResultsLocked()
		m.revision = nonce()
		if m.save() != nil {
			m.problem = "storage"
		}
	}()
}
func (m *Manager) Stop()                            { _ = m.stop(false, "") }
func (m *Manager) Disconnect(revision string) error { return m.stop(true, revision) }
func (m *Manager) stop(clear bool, revision string) error {
	// Cancel before waiting for a potentially slow settings probe. A stale
	// disconnect request cannot interrupt a subsequent binding.
	m.mu.Lock()
	if clear && revision != m.revision {
		m.mu.Unlock()
		return errors.New("expired")
	}
	old := m.active.Load()
	if old != nil {
		old.cancel()
	}
	m.mu.Unlock()
	m.ops.Lock()
	defer m.ops.Unlock()
	if clear {
		m.mu.Lock()
		stale := old != m.active.Load() || (old == nil && revision != m.revision)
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
	// A shutdown can interrupt the poller's storage backoff. Keep the old
	// cursor for redelivery, but persist any pending revocation if possible.
	if !clear && m.routingDirty {
		_ = m.save()
	}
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
	m.state = persisted{StudioLanguage: m.state.StudioLanguage}
	m.pending = user{}
	m.until = time.Time{}
	m.secret, m.problem, m.candidate, m.code = "", "", "", ""
	m.revision = nonce()
	m.actions, m.replies = nil, nil
	m.tags = nil
	m.volatile = false
	m.routingDirty = false
	m.current = Target{}
	return nil
}
func (m *Manager) Test(ctx context.Context) error {
	m.ops.Lock()
	defer m.ops.Unlock()
	c := m.active.Load()
	if !m.live(c) {
		return errors.New("expired")
	}
	probeCtx, cancel := context.WithCancel(ctx)
	defer cancel()
	stop := context.AfterFunc(c.ctx, cancel)
	defer stop()
	me, err := c.api.probe(probeCtx)
	if err != nil {
		return err
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	if !m.live(c) || me.ID != m.state.Bot.ID {
		return errAuth
	}
	if me.Topics != m.state.Bot.Topics || me.Sidebar != m.state.Bot.Sidebar || me.Username != m.state.Bot.Username {
		m.state.Bot = me
		if !me.Topics && m.state.Settings.Topics {
			m.state.Settings.Topics = false
			m.state.TopicFallback = true
			m.state.TopicError = "disabled"
			m.resetRouting(c, true)
		} else if me.Topics {
			m.state.TopicFallback = false
			m.state.TopicError = ""
			if m.state.Settings.Topics && !me.Sidebar {
				m.state.TopicError = "sidebar"
			}
		}
		if m.save() != nil {
			m.problem = "storage"
			return errors.New("storage")
		}
	}
	if m.state.Owner != 0 {
		_, err = m.send(c, 0, 0, m.tr("✅ MeshDesk 连接测试成功", "✅ MeshDesk connection OK"), nil)
	}
	return err
}

func (m *Manager) poll(c *connection) {
	m.retryReceipts(c)
	delay := time.Second
	for m.live(c) {
		m.mu.Lock()
		if !m.live(c) {
			m.mu.Unlock()
			return
		}
		offset := m.state.nextOffset(time.Now().Unix())
		deadline := m.until
		// Retry the local state independently of the network. Telegram may
		// have expired the update by the time polling succeeds again.
		if m.routingDirty {
			_ = m.save()
		}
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
	if !m.live(c) {
		m.mu.Unlock()
		return nil
	}
	if !m.routingDirty {
		m.problem = ""
	}
	// A preceding reply can block or its cursor write can fail. Revoke all
	// authenticated closures under the same lock as TopicCurrent before either
	// can happen. The first successful save persists the revocations, but only
	// process advances the durable cursor or executes a command.
	now := time.Now().Unix()
	next := m.state.nextOffset(now)
	// A main-menu button may refer to a topic without being posted in it.
	// Resolve earlier opens against the mapping *before* revoking it. Otherwise
	// creating a replacement topic would undo the user's later close. Invalidate
	// only the consumed button keys, including across a failed cursor save.
	opens := make(map[int64][]string)
	for _, u := range batch {
		if u.ID < next {
			continue
		}
		next = u.ID + 1
		if q := u.Callback; q != nil {
			if th := m.openButtonThread(q); th != 0 {
				opens[th] = append(opens[th], q.Data)
			}
			continue
		}
		if th := m.revokeClosedTopicLocked(u, now); th != 0 {
			for _, key := range opens[th] {
				delete(m.actions, key)
			}
		}
	}
	m.mu.Unlock()
	for _, u := range batch {
		if err := m.process(c, u); err != nil {
			return err
		}
	}
	// Handle newly received commands before potentially slow outbox retries.
	m.retryReceipts(c)
	return nil
}

func (st *persisted) nextOffset(now int64) int64 {
	if st.LastUpdate > 0 && now-st.LastUpdate >= 7*86400 {
		return 0
	}
	return st.Offset
}

func (st *persisted) validEnvelope(msg *message, now int64) bool {
	return msg != nil && msg.Date <= now+30 && msg.Date >= st.Since &&
		!msg.From.Bot && msg.From.ID > 0 && msg.From.ID == msg.Chat.ID && msg.Chat.Type == "private" && len(msg.Forward) == 0
}

func (m *Manager) revokeClosedTopicLocked(u update, now int64) int64 {
	msg := u.Message
	st := &m.state
	if u.Callback != nil || !st.validEnvelope(msg, now) || msg.From.ID != st.Owner ||
		msg.Thread <= 0 || len(msg.Closed) == 0 || msg.Closed[0] != '{' || st.Threads[msg.Thread].ID == "" {
		return 0
	}
	delete(st.Paused, msg.Thread)
	delete(st.Threads, msg.Thread)
	m.pruneResultsLocked()
	for key, button := range m.actions {
		if button.thread == msg.Thread {
			delete(m.actions, key)
		}
	}
	if m.file != "" && !m.volatile {
		m.routingDirty = true
	}
	return msg.Thread
}

func (m *Manager) process(c *connection, u update) error {
	c.route.Lock()
	defer c.route.Unlock()
	m.mu.Lock()
	defer m.mu.Unlock()
	if !m.live(c) {
		return nil
	}
	st := &m.state
	now := time.Now()
	if u.ID < st.nextOffset(now.Unix()) {
		return nil
	}
	msg := u.Message
	// Closing a topic or leaving a selection must still revoke its route
	// after a long outage. Only fresh messages may initiate an action.
	validEnvelope := st.validEnvelope(msg, now.Unix())
	validMessage := validEnvelope && msg.Date >= now.Unix()-300
	off, last, name := st.Offset, st.LastUpdate, st.OwnerName
	if st.Settings.FollowStudio && st.Owner != 0 && ((validMessage && msg.From.ID == st.Owner) || (u.Callback != nil && m.ownerCallback(u.Callback))) {
		m.syncStudioLocked(m.backend.Projects())
	}
	// Refresh old bindings only from the verified owner's private updates.
	if q := u.Callback; q != nil {
		if m.ownerCallback(q) {
			st.OwnerName = q.From.displayName()
		}
	} else if validMessage && msg.From.ID == st.Owner {
		st.OwnerName = msg.From.displayName()
	}
	var deliver func()
	var rec *receipt
	if u.Callback != nil {
		deliver = m.planClick(c, u.Callback)
	} else if validEnvelope && msg.From.ID == st.Owner && len(msg.Closed) == 0 && strings.TrimSpace(msg.Text) != "" {
		deliver, rec = m.planRoute(c, msg, strings.TrimSpace(msg.Text), validMessage)
	}
	oldOverflow := st.Overflow
	if rec != nil && len(st.Receipts) >= maxReceipts {
		// Commit an explicit refusal with the cursor. Uncertain outcomes in
		// the outbox cannot safely be evicted to make room for new work.
		next := &receiptOverflow{Count: 1, LastMessage: rec.Message}
		if oldOverflow != nil {
			next.Count += oldOverflow.Count
		}
		st.Overflow = next
		rec = nil
		deliver = func() { m.sendOverflowLocked(c) }
	} else if rec != nil {
		st.Receipts = append(st.Receipts, rec)
	}
	m.revokeClosedTopicLocked(u, now.Unix())
	st.Offset, st.LastUpdate = u.ID+1, now.Unix()
	// Commit the deduplication cursor before any side effects. Do not replay
	// uncertain executions after a crash.
	if m.save() != nil {
		st.Overflow = oldOverflow
		if rec != nil {
			st.Receipts = st.Receipts[:len(st.Receipts)-1]
		}
		st.Offset, st.LastUpdate, st.OwnerName = off, last, name
		m.routingDirty = true
		m.problem = "storage"
		return errors.New("storage")
	}
	if u.Callback != nil {
		if deliver != nil {
			deliver()
		}
		return nil
	}
	if !validMessage || len(msg.Closed) != 0 {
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
	if deliver != nil {
		deliver()
	}
	return nil
}
func (m *Manager) tr(zh, en string) string {
	lang := m.state.Settings.Language
	if lang == "en" || (lang != "zh" && m.state.StudioLanguage == "en") {
		return en
	}
	return zh
}
func number(i int64) string { return strconv.FormatInt(i, 10) }
