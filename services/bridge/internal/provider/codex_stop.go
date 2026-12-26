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
