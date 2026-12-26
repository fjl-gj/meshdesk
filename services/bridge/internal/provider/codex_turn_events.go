package provider

import (
	"encoding/json"
	"errors"
	"sync"
)

func codexTurnID(raw json.RawMessage) string {
	var ids struct {
		TurnID string `json:"turnId"`
		Turn   struct {
			ID string `json:"id"`
		} `json:"turn"`
	}
	if json.Unmarshal(raw, &ids) != nil {
		return ""
	}
	if ids.TurnID == "" {
		return ids.Turn.ID
	}
	if ids.Turn.ID != "" && ids.Turn.ID != ids.TurnID {
		return ""
	}
	return ids.TurnID
}

// The reader also delivers the turn/start reply. It must not block waiting for
// that reply, even when Codex starts sending notifications first.
type codexTurnEvents struct {
	mu           sync.Mutex
	id           string
	done         bool
	pending      []codexRPCMsg
	pendingBytes int
	deliver      func(string, json.RawMessage)
}

const maxCodexEarlyEventBytes = 4 << 20

func (e *codexTurnEvents) receive(method string, params json.RawMessage) {
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.done {
		return
	}
	if e.id == "" {
		e.pendingBytes += len(params) + len(method)
		if e.pendingBytes > maxCodexEarlyEventBytes || len(e.pending) >= 4096 {
			e.done = true
			e.pending = nil
			return
		}
		e.pending = append(e.pending, codexRPCMsg{Method: method, Params: params})
		return
	}
	e.forward(method, params)
}

func (e *codexTurnEvents) bind(id string) error {
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.done {
		return errors.New("codex turn/start notification buffer exceeded")
	}
	e.id = id
	for _, msg := range e.pending {
		e.forward(msg.Method, msg.Params)
	}
	e.pending = nil
	return nil
}

func (e *codexTurnEvents) forward(method string, params json.RawMessage) {
	if e.done || codexTurnID(params) != e.id {
		return
	}
	e.done = method == "turn/completed"
	e.deliver(method, params)
}
