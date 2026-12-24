package server

import (
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/discovery"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/store"
)

type syncPatchBody struct {
	PromptTemplates   *[]store.PromptTemplateItem `json:"promptTemplates"`
	WatchedSessions   *[]string                   `json:"watchedSessions"`
	CollapsedProjects *[]string                   `json:"collapsedProjects"`
}

func (s *Server) initSyncAndCaches(dataDir string) {
	if dataDir == "" {
		return
	}
	s.mu.Lock()
	s.loadAccessLocked(filepath.Join(dataDir, "project_access.json"))
	s.loadQueueLocked(filepath.Join(dataDir, "session_queue.json"))
	s.syncStore = store.NewSyncStore(filepath.Join(dataDir, "workspace_sync.json"))
	s.sessionsCachePath = filepath.Join(dataDir, "sessions_cache.json")
	cachePath := s.sessionsCachePath
	s.mu.Unlock()

	if raw, err := os.ReadFile(cachePath); err == nil {
		var disk []discovery.SessionSummary
		if json.Unmarshal(raw, &disk) == nil && len(disk) > 0 {
			s.mu.Lock()
			if s.sessionsCache == nil {
				s.sessionsCache = disk
			}
			s.mu.Unlock()
		}
	}
}

func (s *Server) flushSessionsCacheDisk(list []discovery.SessionSummary, force bool) {
	s.mu.Lock()
	path := s.sessionsCachePath
	if path == "" || (!force && time.Since(s.sessionsFlushedAt) < 10*time.Second) {
		s.mu.Unlock()
		return
	}
	s.sessionsFlushedAt = time.Now()
	s.mu.Unlock()

	data, err := json.Marshal(list)
	if err != nil {
		return
	}
	_ = os.MkdirAll(filepath.Dir(path), 0o700)
	tmp := path + ".tmp"
	if os.WriteFile(tmp, data, 0o600) == nil {
		_ = os.Rename(tmp, path)
	}
}

func (s *Server) flushAllCachesToDisk(source string) map[string]any {
	s.invalidateSessionsCache()
	sessions := s.listMergedSessions()
	s.flushSessionsCacheDisk(sessions, true)
	if s.syncStore != nil {
		_ = s.syncStore.Flush()
	}
	now := time.Now().UTC()
	s.emitHubEvent(HubEvent{Type: "cache_flushed", Source: source})
	return map[string]any{
		"ok":        true,
		"sessions":  len(sessions),
		"flushedAt": now.Format(time.RFC3339),
	}
}

func (s *Server) getSyncState() store.WorkspaceSyncState {
	s.mu.RLock()
	st := s.syncStore
	s.mu.RUnlock()
	if st == nil {
		return store.WorkspaceSyncState{}
	}
	return st.Get()
}

func (s *Server) applySyncPatch(patch syncPatchBody, source string) (store.WorkspaceSyncState, error) {
	s.mu.RLock()
	st := s.syncStore
	s.mu.RUnlock()
	if st == nil {
		return store.WorkspaceSyncState{}, nil
	}
	next, err := st.Update(patch)
	if err == nil {
		s.emitHubEvent(HubEvent{Type: "sync_updated", Source: source})
	}
	return next, err
}

func (s *Server) handleGetSyncE2EE(w http.ResponseWriter, r *http.Request) {
	writeEncryptedJSON(w, r, http.StatusOK, s.getSyncState())
}

func (s *Server) handlePutSyncE2EE(w http.ResponseWriter, r *http.Request) {
	var body syncPatchBody
	if err := readEncryptedJSON(r, &body); err != nil {
		writeEncryptedJSON(w, r, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}
	next, err := s.applySyncPatch(body, "mobile")
	if err != nil {
		writeEncryptedJSON(w, r, http.StatusInternalServerError, map[string]string{"error": err.Error()})
		return
	}
	writeEncryptedJSON(w, r, http.StatusOK, next)
}

func (s *Server) handleFlushCacheE2EE(w http.ResponseWriter, r *http.Request) {
	writeEncryptedJSON(w, r, http.StatusOK, s.flushAllCachesToDisk("mobile"))
}

func (s *Server) handleLocalGetSync(w http.ResponseWriter) {
	writePlainJSON(w, http.StatusOK, s.getSyncState())
}

func (s *Server) handleLocalPutSync(w http.ResponseWriter, r *http.Request) {
	var body syncPatchBody
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 2<<20)).Decode(&body); err != nil {
		writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}
	next, err := s.applySyncPatch(body, "desktop")
	if err != nil {
		writePlainJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
		return
	}
	writePlainJSON(w, http.StatusOK, next)
}

func (s *Server) handleLocalFlushCache(w http.ResponseWriter) {
	writePlainJSON(w, http.StatusOK, s.flushAllCachesToDisk("desktop"))
}
