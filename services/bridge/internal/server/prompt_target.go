package server

import (
	"strings"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/discovery"
)

const changedTarget = "会话项目、来源或权限已变化，请刷新并重新选择原会话"

type promptBody struct {
	Prompt          string        `json:"prompt"`
	Model           string        `json:"model"`
	ReasoningEffort string        `json:"reasoningEffort"`
	ExpectedTarget  *promptTarget `json:"expectedTarget"`
}

// This is a precondition, never a grant. The policy is checked separately
// at admission and again before executing the turn.
type promptTarget struct {
	ProviderID         string `json:"providerId"`
	Workdir            string `json:"workdir"`
	OriginForm         string `json:"originForm"`
	CanonicalSessionID string `json:"canonicalSessionId"`
	ProjectAccess      string `json:"projectAccess"`
}

func (p promptTarget) matches(d *discovery.SessionDetail) bool {
	return d.ProviderID == p.ProviderID && d.ID == p.CanonicalSessionID && d.OriginForm == p.OriginForm &&
		p.Workdir != "" && pathKey(d.Workdir) == pathKey(p.Workdir)
}

type legacyTargetKey struct {
	device, id string
	local      bool
}

func nativeLink(id, provider string) bool {
	prefix := nativePrefixes[provider]
	return prefix != "" && strings.HasPrefix(id, prefix)
}

// Old clients only send the public ID. A second view of a different
// project cannot invalidate a still-open composer on the same device.
// Keep that ID ambiguous for legacy sends, even after another refresh.
func (s *Server) rememberNativeTarget(a taskActor, id string, d *discovery.SessionDetail, level accessLevel) {
	if level < chat || !nativeLink(id, d.ProviderID) {
		return
	}
	key := legacyTargetKey{a.device, id, a.local}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.legacyTargets == nil {
		s.legacyTargets = make(map[legacyTargetKey]promptTarget)
	}
	if old, seen := s.legacyTargets[key]; seen {
		if !old.matches(d) {
			s.legacyTargets[key] = promptTarget{}
			return
		}
		level = min(level, parseAccess(old.ProjectAccess))
	}
	s.legacyTargets[key] = promptTarget{d.ProviderID, d.Workdir, d.OriginForm, d.ID, level.String()}
}

// A Bridge-created ID has a fixed project. For native links a legacy
// client must have opened a matching detail in this Studio process.
func (s *Server) pinPrompt(a taskActor, id string, d *discovery.SessionDetail, target *promptTarget, need accessLevel) bool {
	_, level := s.policy().resolve(d.Workdir)
	if target == nil && nativeLink(id, d.ProviderID) {
		s.mu.RLock()
		legacy := s.legacyTargets[legacyTargetKey{a.device, id, a.local}]
		s.mu.RUnlock()
		target = &legacy
	}
	if target != nil {
		if !target.matches(d) {
			return false
		}
		level = min(level, parseAccess(target.ProjectAccess))
	}
	d.ProjectAccess = level.String()
	return level >= need
}
