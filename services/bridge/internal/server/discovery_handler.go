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
	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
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

func (s *Server) listMergedSessions() []discovery.SessionSummary {
	s.mu.RLock()
	if time.Since(s.sessionsAt) < 3*time.Second && s.sessionsCache != nil {
		cached := append([]discovery.SessionSummary(nil), s.sessionsCache...)
		s.mu.RUnlock()
		return cached
	}
	s.mu.RUnlock()

	var (
		agyList []discovery.SessionSummary
		cdxList []discovery.SessionSummary
		cldList []discovery.SessionSummary
		wg      sync.WaitGroup
	)
	if s.brainDir != "" {
		wg.Add(1)
		go func() {
			defer wg.Done()
			agyList = discovery.ListAntigravitySessions(s.brainDir, 60)
		}()
	}
	if s.codexIdx != nil {
		wg.Add(1)
		go func() {
			defer wg.Done()
			cdxList = s.codexIdx.List(60)
		}()
	}
	if s.claudeIdx != nil {
		wg.Add(1)
		go func() {
			defer wg.Done()
			cldList = s.claudeIdx.List(60)
		}()
	}
	wg.Wait()

	local := make([]discovery.SessionSummary, 0, len(agyList)+len(cdxList)+len(cldList))
	handoffMeta := make(map[string]discovery.SessionSummary)
	for _, s := range agyList {
		if provider.IsAgyHandoffChild(s.RemoteSessionID) {
			handoffMeta[s.RemoteSessionID] = s
			continue
		}
		local = append(local, s)
	}
	for i := range local {
		if local[i].ProviderID == "antigravity" {
			if cid := provider.GetAgyHandoffID(local[i].RemoteSessionID); cid != "" {
				if child, ok := handoffMeta[cid]; ok {
					if child.Running {
						local[i].Running = true
					}
					if child.UpdatedAt.After(local[i].UpdatedAt) {
						local[i].UpdatedAt = child.UpdatedAt
					}
				}
			}
		}
	}
	local = append(local, cdxList...)
	local = append(local, cldList...)

	localByRemote := make(map[string]int, len(local))
	for i := range local {
		if s.isSessionActive(local[i].ID, local[i].RemoteSessionID) {
			local[i].Running = true
		}
		if local[i].RemoteSessionID != "" {
			localByRemote[local[i].ProviderID+":"+local[i].RemoteSessionID] = i
		}
	}

	all := make([]discovery.SessionSummary, 0, len(local)+16)
	all = append(all, local...)
	for _, b := range s.store.List() {
		active := s.isSessionActive(b.ID, b.RemoteSessionID)
		if b.RemoteSessionID != "" {
			if idx, ok := localByRemote[b.ProviderID+":"+b.RemoteSessionID]; ok {
				if active {
					all[idx].Running = true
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
			Running:         active,
			RemoteSessionID: b.RemoteSessionID,
			Source:          "bridge",
			UpdatedAt:       b.UpdatedAt,
		})
	}
	sort.Slice(all, func(i, j int) bool { return all[i].UpdatedAt.After(all[j].UpdatedAt) })
	s.mu.Lock()
	s.sessionsCache = append([]discovery.SessionSummary(nil), all...)
	s.sessionsAt = time.Now()
	s.mu.Unlock()
	return all
}

func (s *Server) loadAnySession(id string) (*discovery.SessionDetail, bool) {
	if strings.HasPrefix(id, "agy_") {
		rawID := strings.TrimPrefix(id, "agy_")
		det, err := discovery.LoadAntigravitySession(s.brainDir, rawID)
		if err != nil {
			return nil, false
		}
		if handoffID := provider.GetAgyHandoffID(rawID); handoffID != "" {
			if child, cerr := discovery.LoadAntigravitySession(s.brainDir, handoffID); cerr == nil {
				for _, m := range child.Messages {
					if m.Role == "user" {
						const marker = "【用户新请求】\n"
						if idx := strings.Index(m.Content, marker); idx >= 0 {
							m.Content = strings.TrimSpace(m.Content[idx+len(marker):])
						}
					}
					m.ID = "ho_" + m.ID
					det.Messages = append(det.Messages, m)
				}
				if child.Running {
					det.Running = true
				}
				if child.UpdatedAt.After(det.UpdatedAt) {
					det.UpdatedAt = child.UpdatedAt
				}
			}
		}
		if s.isSessionActive(det.ID, det.RemoteSessionID) {
			det.Running = true
		}
		return det, true
	}
	if strings.HasPrefix(id, "cdx_") && s.codexIdx != nil {
		det, err := s.codexIdx.Load(strings.TrimPrefix(id, "cdx_"))
		if err != nil {
			return nil, false
		}
		if s.isSessionActive(det.ID, det.RemoteSessionID) {
			det.Running = true
		}
		return det, true
	}
	if strings.HasPrefix(id, "cld_") && s.claudeIdx != nil {
		det, err := s.claudeIdx.Load(strings.TrimPrefix(id, "cld_"))
		if err != nil {
			return nil, false
		}
		if s.isSessionActive(det.ID, det.RemoteSessionID) {
			det.Running = true
		}
		return det, true
	}
	sess, ok := s.store.Get(id)
	if !ok {
		return nil, false
	}
	return &discovery.SessionDetail{
		SessionSummary: discovery.SessionSummary{
			ID:              sess.ID,
			ProviderID:      sess.ProviderID,
			Title:           sess.Title,
			Workdir:         sess.Workdir,
			Model:           sess.Model,
			Running:         s.isSessionActive(sess.ID, sess.RemoteSessionID),
			RemoteSessionID: sess.RemoteSessionID,
			Source:          "bridge",
			UpdatedAt:       sess.UpdatedAt,
		},
		Messages: sess.Messages,
	}, true
}

func (s *Server) handleReadArtifact(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	if !strings.HasPrefix(id, "agy_") {
		writeEncryptedJSON(w, r, http.StatusNotFound, map[string]string{"error": "artifacts only available for Antigravity sessions"})
		return
	}
	rawID := strings.TrimPrefix(id, "agy_")
	if strings.ContainsAny(rawID, `/\..`) {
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
	sessDir := filepath.Join(s.brainDir, rawID)
	full, err := discovery.ResolveSafeArtifactPath(sessDir, body.Path)
	if err != nil {
		writeEncryptedJSON(w, r, http.StatusForbidden, map[string]string{"error": err.Error()})
		return
	}
	f, err := os.Open(full)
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
