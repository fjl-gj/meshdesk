package provider

import "sort"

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
