package server

import (
	"encoding/json"
	"errors"
	"log"
	"os"
	"path/filepath"
)

// The journal is deliberately not an executable queue. A crash may occur
// after the provider accepts a turn but before we learn of its outcome.
// Never reconstruct grant contexts or automatically replay uncertain work.
type savedTurn struct {
	QueuedTurn
	Session          string
	Provider         string
	Origin, NativeID string
	Dir              string
	Device           string
}

func (s *Server) loadQueueLocked(path string) {
	s.queuePath = path
	raw, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		return
	}
	var list []savedTurn
	if err != nil || json.Unmarshal(raw, &list) != nil || list == nil {
		s.queueBroken = true
		log.Print("MeshDesk: 无法读取任务恢复记录，保留原文件，暂停新任务")
		return
	}
	s.interrupted = make(map[string][]QueuedTurn)
	for _, entry := range list {
		if entry.Session == "" || entry.Dir == "" || entry.Provider == "" || entry.ID == "" {
			continue
		}
		q := entry.QueuedTurn
		q.provider, q.dir, q.device, q.Interrupted = entry.Provider, entry.Dir, entry.Device, true
		q.origin, q.nativeID = entry.Origin, entry.NativeID
		s.interrupted[entry.Session] = append(s.interrupted[entry.Session], q)
	}
}

// Called under s.mu on state transitions, never for token updates.
func (s *Server) saveQueueLocked() bool {
	if s.queuePath == "" {
		return true
	}
	if s.queueBroken {
		return false
	}
	list := make([]savedTurn, 0)
	add := func(id string, q QueuedTurn) {
		list = append(list, savedTurn{QueuedTurn: q, Session: id, Provider: q.provider, Dir: q.dir, Device: q.device, Origin: q.origin, NativeID: q.nativeID})
	}
	for id, run := range s.runs {
		if id != run.id {
			continue
		}
		add(id, QueuedTurn{ID: run.runID, Prompt: run.prompt, CreatedAt: run.started, Source: run.source, WasRunning: true, dir: run.dir, provider: run.provider, device: run.device, origin: run.origin, nativeID: run.nativeID})
	}
	for _, group := range []map[string][]QueuedTurn{s.interrupted, s.queues} {
		for id, items := range group {
			for _, q := range items {
				add(id, q)
			}
		}
	}
	f, err := os.CreateTemp(filepath.Dir(s.queuePath), ".queue-*")
	if err == nil {
		err = json.NewEncoder(f).Encode(list)
		if err == nil {
			err = f.Sync()
		}
		if closeErr := f.Close(); err == nil {
			err = closeErr
		}
		if err == nil {
			err = os.Rename(f.Name(), s.queuePath)
		}
		if err != nil {
			_ = os.Remove(f.Name())
		}
	}
	if err != nil {
		log.Print("MeshDesk: 任务状态写入失败，请检查存储")
	}
	return err == nil
}
