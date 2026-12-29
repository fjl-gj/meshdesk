package server

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"path/filepath"
	"sort"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/telegrambot"
)

func (b *chatBackend) Access(dir string) string {
	path, level := b.s.policy().resolve(dir)
	if pathKey(path) != pathKey(dir) {
		return "hidden"
	}
	return level.String()
}

// The Telegram allowlist is exact, including for nested worktrees. Never
// substitute a clone's remote, display name or parent for a selected directory.
func (b *chatBackend) Projects() []telegrambot.Project {
	rows := b.s.listMergedSessions()
	p := b.s.policy()
	result := []telegrambot.Project{}
	seen := map[string]bool{}
	add := func(dir string) {
		path, a := p.resolve(dir)
		if a < view || seen[pathKey(path)] {
			return
		}
		seen[pathKey(path)] = true
		result = append(result, telegrambot.Project{Dir: path, Name: filepath.Base(path), Access: a.String()})
	}
	for _, dir := range b.s.getAllowedDirs() {
		add(dir)
	}
	for _, row := range rows {
		add(row.Workdir)
	}
	sort.Slice(result, func(i, j int) bool { return result[i].Dir < result[j].Dir })
	return result
}

func (b *chatBackend) StartTelegram(job *telegrambot.Job, prompt string) (bool, error) {
	t := job.Target
	ctx := job.Grant.Context
	s := b.s
	if !job.Own() || !job.Grant.CanChat() || ctx.Err() != nil || s.tgBot.Capture(t.Dir) != job.Grant {
		return false, errors.New("revoked")
	}
	sess, ok := s.loadAnySession(t.ID)
	if !ok || sess.ProviderID != t.Provider || pathKey(sess.Workdir) != pathKey(t.Dir) || (t.OriginForm != "" && t.OriginForm != sess.OriginForm) {
		return false, errors.New("changed")
	}
	prov, ok := s.registry.Get(t.Provider)
	if !ok || !prov.Info().Available {
		return false, errors.New("unavailable")
	}
	dir, err := s.projectDir(t.Dir, chat)
	if err != nil || pathKey(dir) != pathKey(t.Dir) {
		return false, errors.New("denied")
	}
	run, queued, _ := s.dispatchChatTurn(t.ID, sess, prov, dir, prompt, sess.Model, "", "telegram", ctx, job)
	if run == nil && !queued {
		return false, errors.New("changed")
	}
	return queued, nil
}

func (s *Server) InitTelegramBot(dir string) {
	if dir == "" || s.auth == nil {
		return
	}
	s.tgBot = telegrambot.New(filepath.Join(dir, "telegram.json"), s.auth.PublicKeyB64(), &chatBackend{s})
	s.tgBot.Resume()
}
func (s *Server) StopTelegramBot() {
	if s.tgBot != nil {
		s.tgBot.Stop()
	}
}

func (s *Server) handleLocalTelegram(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
	m := s.tgBot
	if m == nil {
		http.NotFound(w, r)
		return
	}
	if r.URL.Path == "/local/telegram/status" && r.Method == "GET" {
		writePlainJSON(w, 200, m.Status())
		return
	}
	var req struct {
		Language    string               `json:"language"`
		ResetTopics bool                 `json:"resetTopics"`
		Token       string               `json:"token"`
		Proxy       string               `json:"proxy"`
		Candidate   string               `json:"candidate"`
		Revision    string               `json:"revision"`
		Settings    telegrambot.Settings `json:"settings"`
	}
	if r.Method != "POST" || json.NewDecoder(r.Body).Decode(&req) != nil {
		writePlainJSON(w, 400, map[string]string{"error": "invalid_request"})
		return
	}
	var err error
	switch r.URL.Path {
	case "/local/telegram/language":
		err = m.SetStudioLanguage(req.Language)
		if err == nil {
			w.WriteHeader(http.StatusNoContent)
			return
		}
	case "/local/telegram/bind":
		err = m.Begin(r.Context(), req.Token, req.Proxy, req.Settings)
	case "/local/telegram/confirm":
		err = m.Confirm(req.Candidate)
	case "/local/telegram/settings":
		err = m.Configure(req.Revision, req.Settings, req.ResetTopics)
	case "/local/telegram/disconnect":
		err = m.Disconnect(req.Revision)
	case "/local/telegram/test":
		err = m.Test(r.Context())
	default:
		http.NotFound(w, r)
		return
	}
	if err != nil {
		writePlainJSON(w, 400, map[string]string{"error": err.Error()})
		return
	}
	if r.URL.Path == "/local/telegram/disconnect" || r.URL.Path == "/local/telegram/settings" || r.URL.Path == "/local/telegram/test" {
		s.pruneTelegramQueue()
	}
	writePlainJSON(w, 200, m.Status())
}

// Drop revoked Telegram prompts immediately. Observers never own a queue item.
func (s *Server) pruneTelegramQueue() {
	var events []HubEvent
	s.mu.Lock()
	for id, q := range s.queues {
		keep := q[:0]
		for _, item := range q {
			if !item.tg.Own() || item.tg.Grant.Context.Err() == nil {
				keep = append(keep, item)
			}
		}
		if len(keep) == len(q) {
			continue
		}
		clear(q[len(keep):])
		if len(keep) == 0 {
			delete(s.queues, id)
		} else {
			s.queues[id] = keep
		}
		events = append(events, HubEvent{Type: "queue_changed", SessionID: id, QueueCount: len(keep), Source: "telegram"})
	}
	if len(events) > 0 {
		s.saveQueueLocked()
	}
	s.mu.Unlock()
	for _, event := range events {
		s.emitHubEvent(event)
	}
}

// Poll counters only. Arbitrary tool output and private reasoning never go to
// Telegram, and a slow Telegram connection cannot block the provider's callback.
func (s *Server) trackTelegram(ctx context.Context, r *detachedRun) {
	if !r.tg.Own() {
		return
	}
	ticker := time.NewTicker(5 * time.Second)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-r.tg.Grant.Context.Done():
			return
		case <-ticker.C:
			r.mu.Lock()
			steps := 0
			for _, e := range r.events {
				if e.Type == "tool" {
					steps++
				}
			}
			finished := r.finished
			r.mu.Unlock()
			if finished {
				return
			}
			s.tgBot.Progress(r.tg, time.Since(r.started), steps)
		}
	}
}
