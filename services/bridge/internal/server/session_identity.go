package server

import (
	"strings"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/discovery"
)

// A public native id is a lookup hint only. Bind it to a Bridge id only
// after checking the provider, actual directory and native thread together.
var nativePrefixes = map[string]string{"codex": "cdx_", "claude": "cld_", "antigravity": "agy_", "dsh": "dsh_", "workbuddy": "wb_"}

func nativeID(provider, remote string) string {
	if prefix := nativePrefixes[provider]; prefix != "" && remote != "" && !strings.ContainsAny(remote, "/\\") && remote != ".." && remote != "." {
		return prefix + remote
	}
	return ""
}

func sameThread(a, b discovery.SessionSummary) bool {
	return a.RemoteSessionID != "" && a.RemoteSessionID == b.RemoteSessionID && a.ProviderID == b.ProviderID &&
		a.Workdir != "" && pathKey(canonicalDir(a.Workdir)) == pathKey(canonicalDir(b.Workdir))
}

func (s *Server) applyBridgeIdentity(row *discovery.SessionSummary, bridgeID string) {
	if row.Workdir == "" || row.RemoteSessionID == "" {
		return
	}
	row.ID, row.Source = bridgeID, "bridge"
	row.PermissionMode = s.GetSessionPermissionMode(bridgeID)
}

// Native history contains turns made outside MeshDesk. Keep one canonical
// id for controls and writes, even when an old bookmark opens the native id.
func (s *Server) resolveLogicalSession(d *discovery.SessionDetail) {
	if s.store == nil || d.RemoteSessionID == "" || d.Workdir == "" {
		return
	}
	var local, bridge *discovery.SessionDetail
	if d.Source == "bridge" {
		key := nativeID(d.ProviderID, d.RemoteSessionID)
		if key == "" {
			return
		}
		local, _ = s.readSession(key)
		bridge = d
	} else {
		local = d
		for _, b := range s.store.List() {
			if b.ProviderID == d.ProviderID && b.RemoteSessionID == d.RemoteSessionID && pathKey(canonicalDir(b.Workdir)) == pathKey(d.Workdir) {
				bridge, _ = s.readSession(b.ID)
				break
			}
		}
	}
	if local == nil || bridge == nil || !sameThread(local.SessionSummary, bridge.SessionSummary) {
		return
	}
	merged := *local
	merged.Workdir = canonicalDir(bridge.Workdir)
	merged.ID, merged.Source = bridge.ID, "bridge"
	if merged.Model == "" {
		merged.Model = bridge.Model
	}
	if merged.Title == "" {
		merged.Title = bridge.Title
	}
	if len(merged.Messages) == 0 || (bridge.UpdatedAt.After(merged.UpdatedAt) && len(bridge.Messages) > len(merged.Messages)) {
		merged.Messages = bridge.Messages
	}
	if bridge.UpdatedAt.After(merged.UpdatedAt) {
		merged.UpdatedAt = bridge.UpdatedAt
	}
	*d = merged
}

func (s *Server) canonicalSessionID(id string) string {
	if s.store == nil || id == "" || s.store.Has(id) {
		return id
	}
	for provider, prefix := range nativePrefixes {
		if !strings.HasPrefix(id, prefix) {
			continue
		}
		if s.store.HasRemote(provider, strings.TrimPrefix(id, prefix)) {
			d, ok := s.loadAnySession(id)
			if ok {
				return d.ID
			}
		}
		break
	}
	return id
}

func (s *Server) matchesTurnTarget(d *discovery.SessionDetail) bool {
	if d.Source != "bridge" || d.RemoteSessionID == "" {
		return true
	}
	key := nativeID(d.ProviderID, d.RemoteSessionID)
	if key == "" {
		return true
	}
	native, ok := s.readSession(key)
	return !ok || sameThread(d.SessionSummary, native.SessionSummary)
}
