package server

import (
	"errors"
	"strings"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/discovery"
)

// A public native id is a lookup hint only. Bind it to a Bridge id only
// after checking the provider, actual directory and native thread together.
var nativePrefixes = map[string]string{"codex": "cdx_", "claude": "cld_", "antigravity": "agy_", "dsh": "dsh_", "workbuddy": "wb_"}

func nativeID(provider, remote string, origin ...string) string {
	if prefix := nativePrefixes[provider]; prefix != "" && remote != "" && !strings.ContainsAny(remote, "/\\") && remote != ".." && remote != "." {
		if provider == "antigravity" && len(origin) > 0 {
			return discovery.AntigravityID(remote, origin[0])
		}
		return prefix + remote
	}
	return ""
}

func sameThread(a, b discovery.SessionSummary) bool {
	return a.RemoteSessionID != "" && a.RemoteSessionID == b.RemoteSessionID && a.ProviderID == b.ProviderID &&
		(a.ProviderID != "antigravity" || a.OriginForm != "" && a.OriginForm == b.OriginForm) &&
		a.Workdir != "" && pathKey(canonicalDir(a.Workdir)) == pathKey(canonicalDir(b.Workdir))
}

func (s *Server) ambiguousNative(id string) bool {
	var suffix string
	if strings.HasPrefix(id, "agy_") {
		suffix = strings.TrimPrefix(id, "agy_")
	} else if s.store != nil {
		if b, ok := s.store.Get(id); ok && b.ProviderID == "antigravity" && b.OriginForm == "" {
			suffix = b.RemoteSessionID
		}
	}
	if suffix == "" {
		return false
	}
	_, err := discovery.ResolveAntigravityOrigin(s.brainDir, suffix)
	return errors.Is(err, discovery.ErrAmbiguousAntigravitySession)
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
		key := nativeID(d.ProviderID, d.RemoteSessionID, d.OriginForm)
		if key == "" {
			return
		}
		local, _ = s.readSession(key)
		bridge = d
	} else {
		local = d
		for _, b := range s.store.List() {
			if b.ProviderID == d.ProviderID && b.RemoteSessionID == d.RemoteSessionID && pathKey(canonicalDir(b.Workdir)) == pathKey(d.Workdir) {
				if candidate, ok := s.readSession(b.ID); ok && sameThread(candidate.SessionSummary, d.SessionSummary) {
					bridge = candidate
					break
				}
			}
		}
	}
	if local == nil || bridge == nil || !sameThread(local.SessionSummary, bridge.SessionSummary) {
		return
	}
	merged := *local
	merged.Workdir = canonicalDir(bridge.Workdir)
	merged.ID, merged.Source = bridge.ID, "bridge"
	if bridge.OriginForm != "" {
		merged.OriginForm = bridge.OriginForm
	}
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
		raw := strings.TrimPrefix(id, prefix)
		legacy := false
		if provider == "antigravity" {
			trimmed := strings.TrimPrefix(strings.TrimPrefix(raw, "~desktop~"), "~cli~")
			legacy, raw = raw == trimmed, trimmed
		}
		if legacy || s.store.HasRemote(provider, raw) {
			d, ok := s.loadAnySession(id)
			if ok {
				return d.ID
			}
		}
		break
	}
	return id
}

// Check the pinned index independently of transcript availability. A
// Bridge-created or gateway session can predate indexing. A discovered
// session must still have a positive match to its original workspace.
func (s *Server) matchesAntigravityProject(origin, raw, dir string, allowUnindexed bool) bool {
	return s.matchAntigravityWorkspace(origin, raw, dir, allowUnindexed, func(origin, id string) (string, error) {
		return discovery.AntigravitySessionWorkspace(s.brainDir, origin, id)
	})
}

func (s *Server) matchAntigravityWorkspace(origin, raw, dir string, allowUnindexed bool, lookup func(string, string) (string, error)) bool {
	want := pathKey(canonicalDir(dir))
	indexed, err := lookup(origin, raw)
	if err != nil || want == "" || (indexed == "" && !allowUnindexed) || (indexed != "" && pathKey(canonicalDir(indexed)) != want) {
		return false
	}
	if other := discovery.AntigravityMirrorOrigin(s.brainDir, origin, raw); other != "" {
		// Two aliases for a single history require positive evidence from
		// both indexes. A missing peer must not grant access by elimination.
		mirror, err := lookup(other, raw)
		return err == nil && indexed != "" && pathKey(canonicalDir(mirror)) == want
	}
	return true
}

// A fresh native catalog and any cached copy must pass the same provenance
// checks before contributing titles or implicitly authorized directories.
func (s *Server) filterAntigravityRows(rows []discovery.SessionSummary) []discovery.SessionSummary {
	lookup := discovery.AntigravityWorkspaceLookup(s.brainDir)
	out := make([]discovery.SessionSummary, 0, len(rows))
	for _, row := range rows {
		if row.ProviderID == "antigravity" && row.RemoteSessionID != "" {
			if row.Workdir == "" {
				// Unindexed transcripts stay in the locked group. Keep only
				// identity, never a title or model derived from the transcript.
				if _, err := lookup(row.OriginForm, row.RemoteSessionID); err != nil ||
					discovery.AntigravityMirrorOrigin(s.brainDir, row.OriginForm, row.RemoteSessionID) != "" {
					continue
				}
				row = discovery.SessionSummary{ID: row.ID, ProviderID: row.ProviderID, RemoteSessionID: row.RemoteSessionID, OriginForm: row.OriginForm, Source: row.Source, ProjectName: "未分组"}
			} else if !s.matchAntigravityWorkspace(row.OriginForm, row.RemoteSessionID, row.Workdir, row.Source == "bridge", lookup) {
				continue
			}
		}
		out = append(out, row)
	}
	return out
}

func (s *Server) matchesTurnTarget(d *discovery.SessionDetail) bool {
	if d.RemoteSessionID == "" {
		return true
	}
	if d.ProviderID == "antigravity" {
		return s.matchesAntigravityProject(d.OriginForm, d.RemoteSessionID, d.Workdir, d.Source == "bridge")
	}
	if d.Source != "bridge" {
		return true
	}
	key := nativeID(d.ProviderID, d.RemoteSessionID, d.OriginForm)
	if key == "" {
		return true
	}
	native, ok := s.readSession(key)
	return !ok || sameThread(d.SessionSummary, native.SessionSummary)
}
