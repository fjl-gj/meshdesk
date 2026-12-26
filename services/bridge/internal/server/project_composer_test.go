package server

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
)

type movingProjectAgent struct {
	gatewayAGY
	calls   chan provider.TurnRequest
	stopped chan bool
	shift   func()
}

func (p *movingProjectAgent) RunTurn(ctx context.Context, r provider.TurnRequest, emit func(provider.StreamEvent)) (provider.TurnResult, error) {
	p.calls <- r
	if r.Prompt == "start-A" {
		select {
		case <-ctx.Done():
			if p.shift != nil {
				p.shift()
			}
			p.stopped <- true
			return provider.TurnResult{}, ctx.Err()
		case <-time.After(7 * time.Second):
			p.stopped <- false
		}
	}
	return provider.TurnResult{RemoteSessionID: r.RemoteSessionID, AssistantText: "ok"}, nil
}

const movingID = "agy_~desktop~demo"

func movingFixture(t *testing.T, mirror bool) (*Server, *movingProjectAgent, string, string, string) {
	t.Helper()
	s, _, a, b, _ := newPolicyFixture(t)
	a, b = canonicalDir(a), canonicalDir(b)
	s.allowedDirs = []string{a, b}
	root := t.TempDir()
	provider.SetProviderPrefsPath(filepath.Join(root, "prefs.json"))
	t.Cleanup(func() { provider.SetProviderPrefsPath("") })
	p := &movingProjectAgent{gatewayAGY: gatewayAGY{fakeGatewayProvider{id: "antigravity"}}, calls: make(chan provider.TurnRequest, 4), stopped: make(chan bool, 2)}
	s.registry = provider.NewRegistry(p)
	s.brainDir = filepath.Join(root, "antigravity", "brain")
	seedNativeRoot(t, root, "antigravity", a)
	if mirror {
		seedNativeRoot(t, root, "antigravity-cli", a)
		linkGatewayTranscripts(t, root)
	}
	return s, p, root, a, b
}

func postMovingSession(t *testing.T, s *Server, mobile bool, action string, body any) int {
	t.Helper()
	w := httptest.NewRecorder()
	path := movingID + "/" + action
	if !mobile {
		data, err := json.Marshal(body)
		if err != nil {
			t.Fatal(err)
		}
		s.handleLocalSessionsRoute(w, httptest.NewRequest("POST", "/local/sessions/"+path, bytes.NewReader(data)))
	} else {
		ctx := context.WithValue(t.Context(), ctxSharedKey, make([]byte, 32))
		ctx = context.WithValue(ctx, ctxReqAAD, []byte("fixture"))
		payload := httptest.NewRecorder()
		writeEncryptedJSON(payload, httptest.NewRequest("POST", "/", nil).WithContext(ctx), 200, body)
		s.mux.ServeHTTP(w, httptest.NewRequest("POST", "/api/v1/sessions/"+path, payload.Body).WithContext(ctx))
	}
	waitRunEnd(t, s, movingID)
	return w.Code
}

// The index moves between a successful detail GET and submission. A fresh
// policy lookup alone would authorize B and discard A's read-only ceiling.
func TestProjectGatewayStaleComposer(t *testing.T) {
	for _, channel := range []string{"pc", "mobile", "wx"} {
		for _, mode := range []string{"stable", "moved", "moved-hidden", "moved-mirror", "mirror-conflict"} {
			t.Run(channel+"-"+mode, func(t *testing.T) {
				s, p, root, a, b := movingFixture(t, strings.Contains(mode, "mirror"))
				if err := s.setAccess(a, "chat"); err != nil {
					t.Fatal(err)
				}
				if mode == "moved-hidden" {
					if err := s.setAccess(b, "hidden"); err != nil {
						t.Fatal(err)
					}
				}
				mobile := channel == "mobile"
				if code := policyRequest(s, mobile, "GET", movingID+"?resolveOnly=1").Code; code != 200 {
					t.Fatal(code)
				}
				bot := &chatBackend{s}
				ref, ok := bot.ResolveSession(movingID)
				if !ok || pathKey(ref.Workdir) != pathKey(a) || ref.Access != "chat" {
					t.Fatal("wrong initial target")
				}
				if mode != "stable" {
					moveGatewayWorkspace(t, root, "antigravity", b)
				}
				if mode == "moved-mirror" {
					moveGatewayWorkspace(t, root, "antigravity-cli", b)
				}
				if channel == "wx" {
					_, err := bot.StartTurn(t.Context(), ref, "from-A")
					if (err == nil) != (mode == "stable") {
						t.Fatalf("unexpected routing: %v", err)
					}
					waitRunEnd(t, s, movingID)
				} else {
					code := postMovingSession(t, s, mobile, "messages", map[string]string{"prompt": "from-A"})
					if mode == "stable" && code != 200 || mode != "stable" && code != 403 && code != 409 {
						t.Fatal(code)
					}
				}
				select {
				case call := <-p.calls:
					if mode != "stable" || pathKey(call.Workdir) != pathKey(a) || call.PermissionMode != "readonly" {
						t.Fatalf("unexpected target: %q, mode=%q", call.Workdir, call.PermissionMode)
					}
				default:
					if mode == "stable" {
						t.Fatal("stable send rejected")
					}
				}
			})
		}
	}
}

func TestProjectGatewaySteerPinsRun(t *testing.T) {
	for _, mode := range []string{"stable", "hidden", "cancel-moved", "moved", "moved-mirror", "during-stop", "stale-target", "bad-id", "empty"} {
		t.Run(mode, func(t *testing.T) {
			s, p, root, a, b := movingFixture(t, mode == "moved-mirror")
			if mode == "hidden" {
				if err := s.setAccess(b, "hidden"); err != nil {
					t.Fatal(err)
				}
			}
			if mode == "during-stop" {
				p.shift = func() { moveGatewayWorkspace(t, root, "antigravity", b) }
			}
			d, ok := s.loadAnySession(movingID)
			if !ok {
				t.Fatal("fixture")
			}
			run, _, _ := s.dispatchOrEnqueueTurn(movingID, d, p, a, "start-A", "", "", "desktop")
			if run == nil {
				t.Fatal("registration")
			}
			defer func() { run.cancel(); waitRunEnd(t, s, movingID) }()
			select {
			case call := <-p.calls:
				if pathKey(call.Workdir) != pathKey(a) {
					t.Fatal("wrong first project")
				}
			case <-time.After(4 * time.Second):
				t.Fatal("start timeout")
			}
			switch mode {
			case "moved", "moved-mirror", "cancel-moved", "hidden":
				moveGatewayWorkspace(t, root, "antigravity", b)
				if mode == "moved-mirror" {
					moveGatewayWorkspace(t, root, "antigravity-cli", b)
				}
				if s.sessionStream(movingID) != nil {
					t.Fatal("new project attached to old stream")
				}
			}
			s.invalidateSessionsCache()
			for _, row := range s.visibleSessions(s.listMergedSessions()) {
				if row.RunID == run.runID && pathKey(row.Workdir) == pathKey(b) {
					t.Fatal("new project displayed old run ID")
				}
			}
			action := "steer?runId=" + run.runID
			body := promptBody{Prompt: "follow-up-for-A"}
			switch mode {
			case "cancel-moved":
				action = "cancel?runId=" + run.runID
			case "bad-id":
				action = "steer?runId=wrong"
			case "stale-target":
				body.ExpectedTarget = &promptTarget{"antigravity", b, "desktop", movingID, "control"}
			case "empty":
				body.Prompt = ""
			}
			raw, err := json.Marshal(body)
			if err != nil {
				t.Fatal(err)
			}
			req := httptest.NewRequest("POST", "/local/sessions/"+movingID+"/"+action, bytes.NewReader(raw))
			w := httptest.NewRecorder()
			s.handleLocalSessionsRoute(w, req)
			var stopped bool
			select {
			case stopped = <-p.stopped:
			default:
			}
			if stopped != (mode == "stable" || mode == "during-stop") {
				t.Fatalf("unexpected stop=%t code=%d", stopped, w.Code)
			}
			select {
			case call := <-p.calls:
				if mode != "stable" || w.Code != 200 || pathKey(call.Workdir) != pathKey(a) {
					t.Fatalf("incorrect follow-up %s, code=%d", call.Workdir, w.Code)
				}
			default:
				if mode == "stable" || w.Code < 400 {
					t.Fatalf("follow-up code=%d", w.Code)
				}
			}
		})
	}
}

func TestProjectGatewayExpectedTarget(t *testing.T) {
	for _, mobile := range []bool{false, true} {
		s, p, root, a, b := movingFixture(t, false)
		initial := promptTarget{"antigravity", a, "desktop", movingID, "chat"}
		send := func(target *promptTarget) int {
			return postMovingSession(t, s, mobile, "messages", promptBody{Prompt: "question", ExpectedTarget: target})
		}
		// A client must pin all dimensions, including origin on the same project.
		for _, change := range []func(*promptTarget){
			func(x *promptTarget) { x.Workdir = b },
			func(x *promptTarget) { x.ProviderID = "codex" },
			func(x *promptTarget) { x.OriginForm = "cli" },
			func(x *promptTarget) { x.CanonicalSessionID = "other" },
			func(x *promptTarget) { x.ProjectAccess = "view" },
		} {
			stale := initial
			change(&stale)
			if code := send(&stale); code != 409 || len(p.calls) != 0 {
				t.Fatalf("target accepted: %+v, code=%d", stale, code)
			}
		}
		if code := send(&initial); code != 200 || len(p.calls) != 1 {
			t.Fatal("valid current target rejected", code)
		}
		if call := <-p.calls; call.PermissionMode != "readonly" {
			t.Fatal("old chat intent expanded after upgrade")
		}
		if policyRequest(s, mobile, "GET", movingID+"?resolveOnly=1").Code != 200 {
			t.Fatal("initial detail")
		}
		moveGatewayWorkspace(t, root, "antigravity", b)
		if policyRequest(s, mobile, "GET", movingID+"?resolveOnly=1").Code != 200 {
			t.Fatal("new detail")
		}
		if send(nil) != 409 || send(&initial) != 409 || len(p.calls) != 0 {
			t.Fatal("another tab retargeted a pending send")
		}
		fresh := initial
		fresh.Workdir = b
		if code := send(&fresh); code != 200 || len(p.calls) != 1 {
			t.Fatal("explicit reselection rejected", code)
		}
		if call := <-p.calls; pathKey(call.Workdir) != pathKey(b) {
			t.Fatal("fresh send routed elsewhere")
		}
	}
}

func TestProjectGatewayAttachmentTarget(t *testing.T) {
	s, _, root, a, b := movingFixture(t, false)
	initial := promptTarget{"antigravity", a, "desktop", movingID, "control"}
	if policyRequest(s, true, "GET", movingID+"?resolveOnly=1").Code != 200 {
		t.Fatal("initial detail")
	}
	changeMode := func() int {
		return postMovingSession(t, s, false, "permission", map[string]any{"mode": "full_access", "expectedTarget": initial})
	}
	if changeMode() != 200 || s.GetSessionPermissionMode(movingID) != "full_access" {
		t.Fatal("could not set permission on A")
	}
	moveGatewayWorkspace(t, root, "antigravity", b)
	send := func(dir string, target *promptTarget) int {
		return postMovingSession(t, s, true, "upload", map[string]any{"workdir": dir, "expectedTarget": target, "dataB64": "YQ==", "fileName": "one.png"})
	}
	if send(a, nil) != 409 || send(b, &initial) != 409 {
		t.Fatal("stale upload target accepted")
	}
	if _, err := os.Stat(filepath.Join(b, ".meshdesk_uploads")); !os.IsNotExist(err) {
		t.Fatal("old attachment reached B")
	}
	if changeMode() != 409 || s.GetSessionPermissionMode(movingID) != "supervised" {
		t.Fatal("old permission reached B")
	}
	initial.Workdir = b
	if send(a, &initial) != 409 || send(b, &initial) != 200 {
		t.Fatal("workdir must match the reselected project")
	}
}
