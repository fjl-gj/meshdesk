package server

import (
	"encoding/base64"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/discovery"
)

func (s *Server) markRunStart(id, remoteID string) {
	s.mu.Lock()
	if id != "" {
		s.activeRuns[id]++
	}
	if remoteID != "" {
		s.activeRuns[remoteID]++
	}
	s.mu.Unlock()
}

func (s *Server) markRunEnd(id, remoteID string) {
	s.mu.Lock()
	for _, k := range []string{id, remoteID} {
		if k == "" {
			continue
		}
		if s.activeRuns[k] <= 1 {
			delete(s.activeRuns, k)
		} else {
			s.activeRuns[k]--
		}
	}
	s.mu.Unlock()
}

func (s *Server) isSessionActive(id, remoteID string) bool {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return (id != "" && s.activeRuns[id] > 0) ||
		(remoteID != "" && s.activeRuns[remoteID] > 0)
}

func (s *Server) invalidateSessionsCache() {
	s.mu.Lock()
	s.sessionsAt = time.Time{}
	s.mu.Unlock()
}

// Resolve volatile turn state after the disk cache. A slow scan must not
// replace an already delivered finish event with a stale running snapshot.
func (s *Server) listMergedSessions() []discovery.SessionSummary {
	rows, _, _ := s.sessionSnapshot(-1)
	return rows
}

// Read the catalog overlay and the bounded completion log under one lock.
// A negative cursor establishes a baseline without replaying old notifications.
func (s *Server) sessionSnapshot(after int64) ([]discovery.SessionSummary, []turnResult, int64) {
	rows := s.listSessionCatalog()
	s.mu.RLock()
	defer s.mu.RUnlock()
	last := make(map[string]turnResult, len(s.recentRuns))
	var completed []turnResult
	var cursor int64
	for _, result := range s.recentRuns {
		last[result.SessionID] = result
		if result.RemoteID != "" {
			last[result.alias] = result
		}
		cursor = result.cursor
		if after >= 0 && cursor > after {
			completed = append(completed, result)
		}
	}
	for i := range rows {
		row := &rows[i]
		run := s.runs[row.ID]
		if run == nil && row.RemoteSessionID != "" {
			run = s.runs[runAlias(row.ProviderID, row.Workdir, row.RemoteSessionID, row.OriginForm)]
		}
		if run != nil {
			row.Running, row.RunID, row.Outcome = true, run.runID, ""
			continue
		}
		result, ok := last[row.ID]
		if !ok && row.RemoteSessionID != "" {
			result, ok = last[runAlias(row.ProviderID, row.Workdir, row.RemoteSessionID, row.OriginForm)]
		}
		if ok && !row.Running {
			row.RunID, row.Outcome = result.RunID, result.Outcome
		}
	}
	return rows, completed, cursor
}

func (s *Server) listSessionCatalog() []discovery.SessionSummary {
	s.mu.RLock()
	if time.Since(s.sessionsAt) < 3*time.Second && s.sessionsCache != nil {
		cached := append([]discovery.SessionSummary(nil), s.sessionsCache...)
		s.mu.RUnlock()
		pendingSet := s.PendingApprovalSessionSet()
		for i := range cached {
			cached[i].HasPendingApproval = pendingSet[cached[i].ID]
			cached[i].PermissionMode = s.GetSessionPermissionMode(cached[i].ID)
		}
		return s.filterAntigravityRows(cached)
	}
	s.mu.RUnlock()

	// Singleflight guard: coalesce concurrent cache-miss scans into a single disk pass.
	s.sessionsFetchMu.Lock()
	defer s.sessionsFetchMu.Unlock()

	s.mu.RLock()
	if time.Since(s.sessionsAt) < 3*time.Second && s.sessionsCache != nil {
		cached := append([]discovery.SessionSummary(nil), s.sessionsCache...)
		s.mu.RUnlock()
		pendingSet := s.PendingApprovalSessionSet()
		for i := range cached {
			cached[i].HasPendingApproval = pendingSet[cached[i].ID]
			cached[i].PermissionMode = s.GetSessionPermissionMode(cached[i].ID)
		}
		return s.filterAntigravityRows(cached)
	}
	s.mu.RUnlock()

	var (
		agyList []discovery.SessionSummary
		cdxList []discovery.SessionSummary
		cldList []discovery.SessionSummary
		dshList []discovery.SessionSummary
		wbList  []discovery.SessionSummary
		wg      sync.WaitGroup
	)
	// Grouping, search and automatic project access all use the full catalog.
	// Apply any display limits only after filtering in the client.
	if s.brainDir != "" {
		wg.Add(1)
		go func() {
			defer wg.Done()
			agyList = discovery.ListAntigravitySessions(s.brainDir, 0)
		}()
	}
	if s.codexIdx != nil {
		wg.Add(1)
		go func() {
			defer wg.Done()
			cdxList = s.codexIdx.List(0)
		}()
	}
	if s.claudeIdx != nil {
		wg.Add(1)
		go func() {
			defer wg.Done()
			cldList = s.claudeIdx.List(0)
		}()
	}
	if s.dshIdx != nil {
		wg.Add(1)
		go func() {
			defer wg.Done()
			dshList = s.dshIdx.List(0)
		}()
	}
	if s.workbuddyIdx != nil {
		wg.Add(1)
		go func() {
			defer wg.Done()
			wbList = s.workbuddyIdx.List(0)
		}()
	}
	wg.Wait()

	local := make([]discovery.SessionSummary, 0, len(agyList)+len(cdxList)+len(cldList)+len(dshList)+len(wbList))
	local = append(local, agyList...)
	local = append(local, cdxList...)
	local = append(local, cldList...)
	local = append(local, dshList...)
	local = append(local, wbList...)

	canonicalRows(local)
	localByRemote := make(map[string]int, len(local))
	for i := range local {
		if local[i].RemoteSessionID != "" && local[i].Workdir != "" {
			localByRemote[runAlias(local[i].ProviderID, local[i].Workdir, local[i].RemoteSessionID, local[i].OriginForm)] = i
		}
	}

	all := make([]discovery.SessionSummary, 0, len(local)+16)
	all = append(all, local...)
	for _, b := range s.store.List() {
		b.Workdir = canonicalDir(b.Workdir)
		if b.RemoteSessionID != "" {
			if b.ProviderID == "antigravity" && b.OriginForm == "" {
				b.OriginForm, _ = discovery.ResolveAntigravityOrigin(s.brainDir, b.RemoteSessionID)
			}
			if idx, ok := localByRemote[runAlias(b.ProviderID, b.Workdir, b.RemoteSessionID, b.OriginForm)]; ok {
				s.applyBridgeIdentity(&all[idx], b.ID)
				if b.OriginForm != "" {
					all[idx].OriginForm = b.OriginForm
				}
				if b.UpdatedAt.After(all[idx].UpdatedAt) {
					all[idx].UpdatedAt = b.UpdatedAt
				}
				continue
			}
		}
		proj := filepath.Base(strings.TrimRight(b.Workdir, `/\`))
		if proj == "" || proj == "." {
			proj = "未分组"
		}
		all = append(all, discovery.SessionSummary{
			ID:              b.ID,
			ProviderID:      b.ProviderID,
			ProjectName:     proj,
			Title:           b.Title,
			Workdir:         b.Workdir,
			Model:           b.Model,
			PermissionMode:  s.GetSessionPermissionMode(b.ID),
			WorktreeBranch:  b.WorktreeBranch,
			RemoteSessionID: b.RemoteSessionID,
			OriginForm:      b.OriginForm,
			Source:          "bridge",
			UpdatedAt:       b.UpdatedAt,
		})
	}
	all = s.filterAntigravityRows(all)
	pendingSet := s.PendingApprovalSessionSet()
	projects := make(map[string]string)
	for i := range all {
		all[i].ProjectKey = projectKey(all[i].Workdir, projects)
		all[i].HasPendingApproval = pendingSet[all[i].ID]
		if all[i].PermissionMode == "" {
			all[i].PermissionMode = s.GetSessionPermissionMode(all[i].ID)
		}
	}
	s.applyNativeOrder(all)
	sort.Slice(all, func(i, j int) bool {
		if all[i].UpdatedAt.Equal(all[j].UpdatedAt) {
			return all[i].ID < all[j].ID
		}
		return all[i].UpdatedAt.After(all[j].UpdatedAt)
	})
	dirs := catalogDirs(all)
	s.mu.Lock()
	s.sessionDirs = dirs
	s.sessionsCache = append([]discovery.SessionSummary(nil), all...)
	s.sessionsAt = time.Now()
	s.mu.Unlock()
	go s.flushSessionsCacheDisk(append([]discovery.SessionSummary(nil), all...), false)
	return all
}

func (s *Server) loadAnySession(id string) (*discovery.SessionDetail, bool) {
	d, ok := s.readSession(id)
	if !ok {
		return nil, false
	}
	copy := *d
	copy.Workdir = canonicalDir(d.Workdir)
	s.resolveLogicalSession(&copy)
	if copy.ProviderID == "antigravity" && !s.matchesTurnTarget(&copy) {
		// Keep the identity for stale links, but never pass a conflicting
		// project, title, body or artifact to a read, warm-up or dispatch.
		return &discovery.SessionDetail{SessionSummary: discovery.SessionSummary{
			ID: copy.ID, ProviderID: copy.ProviderID, Source: copy.Source,
			RemoteSessionID: copy.RemoteSessionID, OriginForm: copy.OriginForm,
		}}, true
	}
	if s.isSessionActive(copy.ID, runAlias(copy.ProviderID, copy.Workdir, copy.RemoteSessionID, copy.OriginForm)) {
		copy.Running = true
	}
	return &copy, true
}
func (s *Server) readSession(id string) (*discovery.SessionDetail, bool) {
	if strings.HasPrefix(id, "agy_") {
		det, err := discovery.LoadAntigravitySession(s.brainDir, strings.TrimPrefix(id, "agy_"))
		if err != nil {
			return nil, false
		}
		return det, true
	}
	if strings.HasPrefix(id, "cdx_") && s.codexIdx != nil {
		det, err := s.codexIdx.Load(strings.TrimPrefix(id, "cdx_"))
		if err != nil {
			return nil, false
		}
		return det, true
	}
	if strings.HasPrefix(id, "cld_") && s.claudeIdx != nil {
		det, err := s.claudeIdx.Load(strings.TrimPrefix(id, "cld_"))
		if err != nil {
			return nil, false
		}
		return det, true
	}
	if strings.HasPrefix(id, "dsh_") && s.dshIdx != nil {
		det, err := s.dshIdx.Load(strings.TrimPrefix(id, "dsh_"))
		if err != nil {
			return nil, false
		}
		return det, true
	}
	if strings.HasPrefix(id, "wb_") && s.workbuddyIdx != nil {
		det, err := s.workbuddyIdx.Load(strings.TrimPrefix(id, "wb_"))
		if err != nil {
			return nil, false
		}
		return det, true
	}
	sess, ok := s.store.Get(id)
	if !ok {
		return nil, false
	}
	if sess.ProviderID == "antigravity" && sess.RemoteSessionID != "" && sess.OriginForm == "" {
		form, err := discovery.ResolveAntigravityOrigin(s.brainDir, sess.RemoteSessionID)
		if err == discovery.ErrAmbiguousAntigravitySession {
			return nil, false
		}
		sess.OriginForm = form
	}
	proj := filepath.Base(strings.TrimRight(sess.Workdir, `/\`))
	if proj == "" || proj == "." {
		proj = "未分组"
	}
	return &discovery.SessionDetail{
		SessionSummary: discovery.SessionSummary{
			ID:          sess.ID,
			ProviderID:  sess.ProviderID,
			ProjectName: proj,
			Title:       sess.Title,
			Workdir:     sess.Workdir,
			Model:       sess.Model,

			RemoteSessionID: sess.RemoteSessionID,
			OriginForm:      sess.OriginForm,
			Source:          "bridge",
			UpdatedAt:       sess.UpdatedAt,
		},
		Messages: sess.Messages,
	}, true
}

func (s *Server) handleReadArtifact(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	sess, ok := s.loadAnySession(id)
	if !ok || sess.ProviderID != "antigravity" || sess.OriginForm == "" || sess.RemoteSessionID == "" {
		writeEncryptedJSON(w, r, http.StatusNotFound, map[string]string{"error": "artifacts only available for Antigravity sessions"})
		return
	}
	key := nativeID(sess.ProviderID, sess.RemoteSessionID, sess.OriginForm)
	// An artifact always requires a positive match to the same project and
	// data root. Never search a sibling history if a file disappears.
	local, found := s.readSession(key)
	if key == "" || !found || !sameThread(sess.SessionSummary, local.SessionSummary) {
		writeEncryptedJSON(w, r, http.StatusNotFound, map[string]string{"error": "会话已变化，请重新选择"})
		return
	}
	if _, err := s.projectDir(local.Workdir, view); err != nil {
		writeEncryptedJSON(w, r, http.StatusForbidden, map[string]string{"error": err.Error()})
		return
	}
	sessDir, err := discovery.AntigravitySessionDir(s.brainDir, strings.TrimPrefix(key, "agy_"))
	if err != nil {
		writeEncryptedJSON(w, r, http.StatusBadRequest, map[string]string{"error": "invalid session id"})
		return
	}
	var body struct {
		Path   string `json:"path"`
		Offset int64  `json:"offset"`
		Limit  int64  `json:"limit"`
	}
	if err := readEncryptedJSON(r, &body); err != nil || body.Path == "" {
		writeEncryptedJSON(w, r, http.StatusBadRequest, map[string]string{"error": "path required"})
		return
	}
	if body.Limit <= 0 || body.Limit > 1024*1024 {
		body.Limit = 512 * 1024
	}
	if _, err := discovery.ResolveSafeArtifactPath(sessDir, body.Path); err != nil {
		writeEncryptedJSON(w, r, http.StatusForbidden, map[string]string{"error": err.Error()})
		return
	}
	f, err := os.OpenInRoot(sessDir, filepath.FromSlash(body.Path))
	if err != nil {
		writeEncryptedJSON(w, r, http.StatusNotFound, map[string]string{"error": "artifact not found"})
		return
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil || info.IsDir() {
		writeEncryptedJSON(w, r, http.StatusBadRequest, map[string]string{"error": "not a file"})
		return
	}
	if body.Offset > 0 {
		if _, err := f.Seek(body.Offset, io.SeekStart); err != nil {
			writeEncryptedJSON(w, r, http.StatusBadRequest, map[string]string{"error": "invalid offset"})
			return
		}
	}
	buf := make([]byte, body.Limit)
	n, err := io.ReadFull(f, buf)
	if err != nil && err != io.EOF && err != io.ErrUnexpectedEOF {
		writeEncryptedJSON(w, r, http.StatusInternalServerError, map[string]string{"error": "read failed"})
		return
	}
	eof := body.Offset+int64(n) >= info.Size()
	writeEncryptedJSON(w, r, http.StatusOK, map[string]any{
		"name":    info.Name(),
		"path":    body.Path,
		"size":    info.Size(),
		"offset":  body.Offset,
		"read":    n,
		"eof":     eof,
		"dataB64": base64.StdEncoding.EncodeToString(buf[:n]),
	})
}
