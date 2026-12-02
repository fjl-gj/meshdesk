package server

import (
	"encoding/base64"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strings"

	"github.com/chrisfang/antigravity-remote-bridge/internal/discovery"
)

func (s *Server) listMergedSessions() []discovery.SessionSummary {
	var all []discovery.SessionSummary
	for _, b := range s.store.List() {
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
			RemoteSessionID: b.RemoteSessionID,
			Source:          "bridge",
			UpdatedAt:       b.UpdatedAt,
		})
	}
	if s.brainDir != "" {
		all = append(all, discovery.ListAntigravitySessions(s.brainDir, 30)...)
	}
	if s.codexIdx != nil {
		all = append(all, s.codexIdx.List(30)...)
	}
	sort.Slice(all, func(i, j int) bool { return all[i].UpdatedAt.After(all[j].UpdatedAt) })
	return all
}

func (s *Server) loadAnySession(id string) (*discovery.SessionDetail, bool) {
	if strings.HasPrefix(id, "agy_") {
		det, err := discovery.LoadAntigravitySession(s.brainDir, strings.TrimPrefix(id, "agy_"))
		return det, err == nil
	}
	if strings.HasPrefix(id, "cdx_") && s.codexIdx != nil {
		det, err := s.codexIdx.Load(strings.TrimPrefix(id, "cdx_"))
		return det, err == nil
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
