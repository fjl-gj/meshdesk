package provider

import "os/exec"

// Keep ownership independent of the stream subscription. An RPC timeout can
// outlive runTurn, and a late turn/completed can arrive during unsubscribe.
// All fields except the immutable identity and done are under pendingMu.
type codexStopGuard struct {
	cmd      *exec.Cmd
	thread   string
	turn     string
	done     chan struct{}
	held     bool
	detached bool
	early    map[string]struct{}
}

// The event subscription (including its buffered reply) ends with runTurn.
// Retain only a bounded set of terminal IDs for an outstanding turn/start
// RPC. No event on its own identifies the owner of the writer reservation.
func (c *codexAppServerClient) recordTerminalLocked(g *codexStopGuard, id string) {
	if id == "" {
		return
	}
	if g.turn != "" {
		if g.turn == id {
			c.confirmStopLocked(g)
		}
		return
	}
	if len(g.early) < 4096 && len(id) <= 1024 {
		if g.early == nil {
			g.early = make(map[string]struct{})
		}
		g.early[id] = struct{}{}
	}
}

func (c *codexAppServerClient) bindStopLocked(g *codexStopGuard, id string) {
	g.turn = id
	if _, complete := g.early[id]; complete {
		c.confirmStopLocked(g)
	}
	g.early = nil
}

func (c *codexAppServerClient) confirmStopLocked(g *codexStopGuard) {
	select {
	case <-g.done:
	default:
		close(g.done)
	}
	if g.detached {
		c.releaseGuardLocked(g)
	}
}

func (c *codexAppServerClient) detachGuard(g *codexStopGuard) {
	c.pendingMu.Lock()
	defer c.pendingMu.Unlock()
	g.detached = true
	if g.held {
		select {
		case <-g.done:
		default:
			return
		}
	}
	c.releaseGuardLocked(g)
}

func (c *codexAppServerClient) releaseGuardLocked(g *codexStopGuard) {
	if c.stopGuards[g.thread] == g {
		delete(c.stopGuards, g.thread)
	}
	c.nativeTurns.CompareAndDelete(g.thread, g)
}
