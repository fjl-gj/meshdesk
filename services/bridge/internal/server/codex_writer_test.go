package server

import (
	"context"
	"fmt"
	"path/filepath"
	"testing"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
)

type codexWriterFixture struct {
	codexOutcomeAgent
	entered chan string
	done    chan struct{}
}

func (p *codexWriterFixture) RunTurn(ctx context.Context, req provider.TurnRequest, emit func(provider.StreamEvent)) (provider.TurnResult, error) {
	p.entered <- req.PermissionMode
	if req.Prompt == "first" {
		<-ctx.Done()
		return provider.TurnResult{StopDone: p.done}, p.result
	}
	if req.Prompt == "test" && req.PermissionMode == "full_access" {
		return provider.TurnResult{StopDone: p.done}, provider.ErrCodexStopUnconfirmed
	}
	return provider.TurnResult{AssistantText: "next"}, nil
}
func TestNativeCodexWriterIsolation(t *testing.T) {
	for _, unknown := range []bool{true, false} {
		for _, same := range []bool{false, true} {
			t.Run(fmt.Sprintf("unknown=%v/same=%v", unknown, same), func(t *testing.T) {
				s, _, a, b, _ := newPolicyFixture(t)
				if same {
					b = a
				}
				p := &codexWriterFixture{entered: make(chan string, 2), done: make(chan struct{})}
				p.result = provider.ErrCodexInterrupted
				if unknown {
					p.result = provider.ErrCodexStopUnconfirmed
				}
				s.registry = provider.NewRegistry(p)
				id := s.store.Create("codex", "first session", a, "").ID
				id2 := s.store.Create("codex", "second session", b, "").ID
				s.SetSessionPermissionMode(id, "full_access")
				s.SetSessionPermissionMode(id2, "full_access")
				d, _ := s.loadAnySession(id)
				d2, _ := s.loadAnySession(id2)
				r, _, _ := s.dispatchChatTurn(id, d, p, a, "first", "", "", "mobile", nil, nil, "owner")
				if r == nil || r.required != control {
					t.Fatal("fixture")
				}
				defer r.cancel()
				select {
				case mode := <-p.entered:
					if mode != "full_access" {
						t.Fatal("mode", mode)
					}
				case <-time.After(3 * time.Second):
					t.Fatal("start timeout")
				}
				next, _, _ := s.dispatchChatTurn(id2, d2, p, b, "next", "", "", "mobile", nil, nil, "owner")
				if next == nil || next.required != control {
					t.Fatal("fixture 2")
				}
				defer next.cancel()
				if same {
					select {
					case <-p.entered:
						t.Fatal("preexisting overlap")
					case <-time.After(80 * time.Millisecond):
					}
				}
				if _, ok := s.cancelTask(taskActor{device: "owner"}, d, r.runID); !ok {
					t.Fatal("stop")
				}
				waitRunEnd(t, s, id)
				if same && unknown {
					select {
					case <-p.entered:
						t.Fatal("second writer admitted despite no confirmed stop")
					case <-time.After(100 * time.Millisecond):
					}
					ctx, cancel := context.WithTimeout(t.Context(), 100*time.Millisecond)
					defer cancel()
					if release, ok := s.acquireWriter(ctx, newWriterFixture(filepath.Dir(a))); ok {
						release()
						t.Fatal("overlapping parent writer entered")
					}
				}
				close(p.done)
				select {
				case mode := <-p.entered:
					waitRunEnd(t, s, id2)
					if mode != "full_access" || next.outcome != "succeeded" {
						t.Errorf("writer failed after confirmation: %s %s", mode, next.outcome)
					}
				case <-time.After(3 * time.Second):
					t.Error("unrelated or confirmed writer blocked")
				}
			})
		}
	}
}

func newWriterFixture(dir string) *detachedRun {
	r := newDetachedRun("test", "", "", func() {})
	r.dir = canonicalDir(dir)
	return r
}

func TestNativeCodexGatewayWriterHold(t *testing.T) {
	for _, stream := range []bool{false, true} {
		t.Run(fmt.Sprintf("stream=%v", stream), func(t *testing.T) {
			s, _, a, b, _ := newPolicyFixture(t)
			s.gwKey = "test"
			p := &codexWriterFixture{entered: make(chan string, 4), done: make(chan struct{})}
			s.registry = provider.NewRegistry(p)
			if code := gatewayRequest(t.Context(), s, "codex", a, "", "full_access", "", stream); code != 502 && !(stream && code == 200) {
				t.Fatalf("unexpected gateway status %d", code)
			}
			if code := gatewayRequest(t.Context(), s, "codex", a, "", "readonly", "", stream); code != 200 {
				t.Fatalf("unrelated reader blocked: %d", code)
			}
			if len(p.entered) != 2 || <-p.entered != "full_access" || <-p.entered != "readonly" {
				t.Fatal("wrong turn count or scope")
			}
			ctx, cancel := context.WithTimeout(t.Context(), 150*time.Millisecond)
			defer cancel()
			if unlock, ok := s.acquireWriter(ctx, newWriterFixture(b)); !ok {
				t.Fatal("independent project blocked")
			} else {
				unlock()
			}
			if unlock, ok := s.acquireWriter(ctx, newWriterFixture(a)); ok {
				unlock()
				t.Fatal("gateway writer released before confirmation")
			}
			close(p.done)
			resumed, stop := context.WithTimeout(t.Context(), 3*time.Second)
			defer stop()
			if unlock, ok := s.acquireWriter(resumed, newWriterFixture(a)); !ok {
				t.Fatal("workspace blocked after confirmed exit")
			} else {
				unlock()
			}
		})
	}
}
