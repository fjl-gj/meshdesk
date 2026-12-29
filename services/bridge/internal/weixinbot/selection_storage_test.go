package weixinbot

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

type selectionRecorder struct {
	*liveFixture
	seen SessionRef
	op   string
}

func (b *selectionRecorder) StartTurn(ctx context.Context, s SessionRef, p string) (bool, error) {
	b.seen = s
	b.op = "prompt"
	return b.liveFixture.StartTurn(ctx, s, p)
}
func (b *selectionRecorder) StopWeixin(ctx context.Context, s SessionRef, q bool) bool {
	b.seen = s
	b.op = "stop"
	return true
}

func TestWeixinSelectionStorageFailure(t *testing.T) {
	for _, mode := range []string{"healthy", "healthy-split", "failure", "failure-split", "failure-received-twice", "failure-stop", "failure-reselect"} {
		t.Run(mode, func(t *testing.T) {
			m, backend := makeRouter(t)
			b := &selectionRecorder{liveFixture: backend}
			m.backend = b
			for i, id := range []string{"a", "b"} {
				dir := filepath.Join(t.TempDir(), id, "same")
				if err := os.MkdirAll(dir, 0700); err != nil {
					t.Fatal(err)
				}
				b.sessions[i].Workdir = dir
				b.sessions[i].OriginForm = []string{"desktop", "cli"}[i]
				b.sessions[i].RunID = "run-" + id
			}
			msg := func(id int64, text string) InboundMsg {
				return InboundMsg{MessageID: id, MessageType: 1, FromUserID: "owner", ContextToken: "test", ItemList: []MsgItem{{Type: 1, TextItem: &TextItem{Text: text}}}}
			}
			list := [][]InboundMsg{{msg(1, "列表")}, {msg(2, "切 1")}, {msg(3, "切 2")}}
			if mode == "failure-received-twice" {
				list[2] = append(list[2], msg(3, "切 2"))
			}
			if mode == "failure-reselect" {
				list[2] = append(list[2], msg(4, "切 2"))
			}
			next := msg(5, "请总结项目 B 的进展")
			if mode == "failure-stop" {
				next = msg(5, "停止")
			}
			if strings.HasSuffix(mode, "split") {
				list = append(list, []InboundMsg{next})
			} else {
				list[2] = append(list[2], next)
			}
			var poll atomic.Int32
			marker := m.store.path + ".tmp"
			var recoverOnce atomic.Bool
			done := make(chan struct{})
			drained := make(chan struct{})
			srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if strings.HasSuffix(r.URL.Path, "getupdates") {
					i := int(poll.Add(1)) - 1
					if i >= len(list) {
						if i == len(list) {
							close(drained)
						}
						select {
						case <-done:
						case <-r.Context().Done():
						}
						return
					}
					if i == 2 {
						if m.store.Get().ActiveSessionID != "a" {
							t.Error("not selected A")
						}
						if strings.HasPrefix(mode, "failure") {
							if err := os.Mkdir(marker, 0700); err != nil {
								t.Error(err)
							}
							recoverOnce.Store(true)
						}
					}
					_ = json.NewEncoder(w).Encode(UpdatesResp{GetUpdatesBuf: fmt.Sprint(i + 1), Msgs: list[i]})
					return
				}
				if recoverOnce.Swap(false) {
					if err := os.Rename(marker, marker+".saved"); err != nil {
						t.Error(err)
					}
				}
				fmt.Fprint(w, `{"ret":0}`)
			}))
			defer srv.Close()
			defer close(done)
			m.SetClient(NewClient(srv.URL))
			if err := m.store.Save(PersistedState{BotToken: "fixture", OwnerUserID: "owner", BaseURL: srv.URL}); err != nil {
				t.Fatal(err)
			}
			m.StartIfPaired()
			defer m.Stop()
			// The next long poll starts only after dispatch and cursor persistence.
			// Don't contend with the poller for the state lock every millisecond.
			select {
			case <-drained:
			case <-time.After(20 * time.Second):
				t.Fatalf("poll stalled after %d requests, cursor %q", poll.Load(), m.store.Get().UpdatesBuf)
			}
			if got := m.store.Get().UpdatesBuf; got != fmt.Sprint(len(list)) {
				t.Fatalf("final in-memory cursor = %q, want %d", got, len(list))
			}
			s := b.seen
			st := NewStateStore(m.store.path).Get()
			if st.UpdatesBuf != fmt.Sprint(len(list)) || !slices.Contains(st.RecentIDs, int64(3)) {
				t.Fatal("poll cursor was committed without the switch ID")
			}
			if strings.HasPrefix(mode, "healthy") || mode == "failure-reselect" {
				if s.ID != "b" || s.Workdir != b.sessions[1].Workdir || s.OriginForm != "cli" ||
					st.ActiveSessionID != "b" || b.starts.Load() != 1 || b.op != "prompt" {
					t.Fatal("confirmed selection did not reach B exactly once")
				}
				return
			}
			if b.op != "" || s.ID != "" || st.ActiveSessionID != "" {
				t.Error("failed switch retained a target or executed a command")
			}
		})
	}
}

func TestWeixinSelectionStorageRestart(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		fmt.Fprint(w, `{"ret":0}`)
	}))
	defer server.Close()
	for _, command := range []string{"切2", "/use 2", "查看２", "新建"} {
		t.Run(command, func(t *testing.T) {
			m, b := makeRouter(t)
			m.SetClient(NewClient(server.URL))
			if err := m.store.Save(PersistedState{
				OwnerUserID: "owner", BaseURL: server.URL, BotToken: "fixture",
				ActiveSessionID: "a", ActiveProvider: "codex", ActiveWorkdir: b.sessions[0].Workdir,
			}); err != nil {
				t.Fatal(err)
			}
			send := func(id int64, text string) {
				m.handleInboundMessage(t.Context(), InboundMsg{MessageType: 1, MessageID: id, FromUserID: "owner",
					ItemList: []MsgItem{{Type: 1, TextItem: &TextItem{Text: text}}}})
			}
			send(1, "列表")
			marker := m.store.path + ".tmp"
			if err := os.Mkdir(marker, 0700); err != nil {
				t.Fatal(err)
			}
			send(2, command)
			if m.Status().ActiveSession != "" {
				t.Fatal("stale target still visible while storage is down")
			}
			if err := os.Remove(marker); err != nil {
				t.Fatal(err)
			}
			m.Stop()
			m = NewManager(m.store.path, b)
			m.SetClient(NewClient(server.URL))
			defer m.Stop()
			st := m.store.Get()
			if st.ActiveSessionID != "" || !slices.Equal(st.RecentIDs, []int64{1, 2}) {
				t.Fatal("shutdown after recovery lost the revocation or duplicate window")
			}
			send(3, "列表")
			send(2, command)
			send(4, "do not forward")
			if b.starts.Load() != 0 || len(b.ListSessions()) != 4 {
				t.Fatal("recorded switch was replayed after restart")
			}
			send(5, "切 2")
			send(6, "explicit")
			if b.starts.Load() != 1 || b.lastRunID != "b" {
				t.Fatal("explicit selection did not resume forwarding")
			}
		})
	}
}

func TestWeixinSelectionStorageBeforeConfirmation(t *testing.T) {
	m, b := makeRouter(t)
	m.backend = &originFixture{b}
	b.sessions[0].OriginForm = "cli"
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		st := NewStateStore(m.store.path).Get()
		if st.ActiveSessionID != "" || !slices.Contains(st.RecentIDs, int64(8)) {
			t.Error("selection not disarmed durably before acknowledgement")
		}
		fmt.Fprint(w, `{"ret":0}`)
	}))
	defer server.Close()
	m.SetClient(NewClient(server.URL))
	if err := m.store.Save(PersistedState{
		OwnerUserID: "owner", BaseURL: server.URL, BotToken: "fixture",
		ActiveSessionID: "a", ActiveProvider: "codex", ActiveWorkdir: b.sessions[0].Workdir, ActiveOrigin: "cli",
	}); err != nil {
		t.Fatal(err)
	}
	m.handleInboundMessage(t.Context(), InboundMsg{MessageID: 8, MessageType: 1, FromUserID: "owner",
		ItemList: []MsgItem{{Type: 1, TextItem: &TextItem{Text: "新建"}}}})
	if st := m.store.Get(); st.ActiveSessionID != "sess-new" || st.ActiveWorkdir != "one/same" || st.ActiveOrigin != "cli" {
		t.Fatal("new session did not inherit the validated project and origin")
	}
}
