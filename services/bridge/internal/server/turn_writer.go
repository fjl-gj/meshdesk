package server

import (
	"context"
	"errors"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
)

// Both the gateway and detached chat turns enter through this wrapper. A
// cancelled caller can leave a writer running in a shared native process.
func (run *detachedRun) execute(prov provider.AgentProvider, ctx context.Context, req provider.TurnRequest, emit func(provider.StreamEvent)) (provider.TurnResult, error) {
	res, err := prov.RunTurn(ctx, req, emit)
	if run.required == control && errors.Is(err, provider.ErrCodexStopUnconfirmed) {
		run.writerBlocked = true
		run.writerDone = res.StopDone
	}
	return res, err
}

func (run *detachedRun) releaseWriter(release func()) {
	if !run.writerBlocked {
		release()
		return
	}
	if run.writerDone == nil {
		// Never infer a safe release from a timeout or missing signal.
		return
	}
	// Let the client see the failure now. The workspace reservation still
	// covers this directory and all overlapping writers while we wait.
	select {
	case <-run.writerDone:
		release()
	default:
		go func(done <-chan struct{}) {
			<-done
			release()
		}(run.writerDone)
	}
}
