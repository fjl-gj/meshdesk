package provider

import (
	"context"
	"sort"
	"strings"
	"time"
)

// Registry stores all registered AgentProvider implementations.
type Registry struct {
	providers map[string]AgentProvider
}

func NewRegistry(list ...AgentProvider) *Registry {
	m := make(map[string]AgentProvider, len(list))
	for _, p := range list {
		m[p.ID()] = p
	}
	return &Registry{providers: m}
}

func (r *Registry) Get(id string) (AgentProvider, bool) {
	p, ok := r.providers[id]
	return p, ok
}

func (r *Registry) ListInfo() []ProviderInfo {
	out := make([]ProviderInfo, 0, len(r.providers))
	for _, p := range r.providers {
		out = append(out, p.Info())
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].Available != out[j].Available {
			return out[i].Available
		}
		return out[i].ID < out[j].ID
	})
	return out
}

// WarmSession pre-resumes an existing session in the warm provider daemon
// so the user's upcoming prompt executes without cold-resume delay.
func (r *Registry) WarmSession(providerID, remoteSessionID, workdir string) {
	if (providerID != "antigravity" && providerID != "dsh") || strings.TrimSpace(remoteSessionID) == "" {
		return
	}
	p, ok := r.Get(providerID)
	if !ok {
		return
	}
	info := p.Info()
	if !info.Available || info.BinaryPath == "" {
		return
	}
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	if providerID == "dsh" {
		getDshACPClient(info.BinaryPath).warmSession(ctx, remoteSessionID, workdir)
		return
	}
	getAgyACPClient(info.BinaryPath, "antigravity").warmSession(ctx, remoteSessionID, workdir)
}
