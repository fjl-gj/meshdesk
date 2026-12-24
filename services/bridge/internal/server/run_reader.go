package server

import (
	"sync"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
)

// A slow HTTP writer never blocks the provider or another subscriber.
// Only start a drain goroutine if the fast channel fills. All following
// events, including the terminal event, must join that same FIFO.
type runReader struct {
	mu               sync.Mutex
	ch               chan provider.StreamEvent
	stop             chan struct{}
	pending          []provider.StreamEvent
	bytes            int
	draining, closed bool
}

func (q *runReader) push(e provider.StreamEvent, final bool) {
	q.mu.Lock()
	defer q.mu.Unlock()
	if q.closed {
		return
	}
	if !q.draining {
		select {
		case q.ch <- e:
			if final {
				q.closed = true
				close(q.ch)
			}
			return
		default:
		}
	}
	// Bound a stalled reader. Closing without a terminal event explicitly
	// requests stream recovery instead of certifying an incomplete answer.
	if !final && (len(q.pending) >= 1024 || q.bytes+len(e.Text) > 4<<20) {
		q.closed = true
		if !q.draining {
			close(q.ch)
		}
		return
	}
	q.bytes += len(e.Text)
	n := len(q.pending)
	if n > 0 && (e.Type == "thought" || e.Type == "delta") && q.pending[n-1].Type == e.Type && len(q.pending[n-1].Text) < 16*1024 {
		q.pending[n-1].Text += e.Text
		q.pending[n-1].Through = e.Seq
	} else {
		q.pending = append(q.pending, e)
	}
	q.closed = final
	if !q.draining {
		q.draining = true
		go q.drain()
	}
}

func (q *runReader) drain() {
	for {
		q.mu.Lock()
		if len(q.pending) == 0 {
			q.draining = false
			if q.closed {
				close(q.ch)
			}
			q.mu.Unlock()
			return
		}
		e := q.pending[0]
		q.pending[0] = provider.StreamEvent{}
		q.pending = q.pending[1:]
		q.bytes -= len(e.Text)
		q.mu.Unlock()
		select {
		case <-q.stop:
			return
		case q.ch <- e:
		}
	}
}
