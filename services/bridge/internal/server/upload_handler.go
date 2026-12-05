package server

import (
	"encoding/base64"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/security"
)

const maxUploadBytes = 8 * 1024 * 1024

var allowedImageExts = map[string]bool{
	".png": true, ".jpg": true, ".jpeg": true, ".webp": true, ".gif": true,
}

func pruneOldUploads(dir string) {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return
	}
	cutoff := time.Now().Add(-24 * time.Hour)
	for _, e := range entries {
		if e.IsDir() {
			continue
		}
		if fi, err := e.Info(); err == nil && fi.ModTime().Before(cutoff) {
			_ = os.Remove(filepath.Join(dir, e.Name()))
		}
	}
}

func (s *Server) handleUploadAttachment(w http.ResponseWriter, r *http.Request) {
	var body struct {
		FileName string `json:"fileName"`
		DataB64  string `json:"dataB64"`
		Workdir  string `json:"workdir"`
	}
	if err := readEncryptedJSON(r, &body); err != nil {
		writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}
	raw, err := base64.StdEncoding.DecodeString(strings.TrimSpace(body.DataB64))
	if err != nil || len(raw) == 0 {
		writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": "图片内容无效"})
		return
	}
	if len(raw) > maxUploadBytes {
		writePlainJSON(w, http.StatusRequestEntityTooLarge, map[string]string{"error": "单张图片不能超过 8MB"})
		return
	}

	ext := strings.ToLower(filepath.Ext(body.FileName))
	if !allowedImageExts[ext] {
		ext = ".png"
	}
	allowedDirs := s.getAllowedDirs()
	baseDir := strings.TrimSpace(body.Workdir)
	if baseDir != "" {
		if safeDir, vErr := security.ValidateWorkdir(baseDir, allowedDirs); vErr == nil {
			baseDir = safeDir
		} else {
			// Outside allowedDirs (e.g. multi-workspace or external desktop session):
			// never write into the untrusted target; safely fall back to the first
			// allowed directory or system temp upload sandbox.
			baseDir = ""
		}
	}
	if baseDir == "" && len(allowedDirs) > 0 {
		baseDir = allowedDirs[0]
	}
	if baseDir == "" {
		baseDir = os.TempDir()
	}
	uploadDir := filepath.Join(baseDir, ".meshdesk_uploads")
	if err := os.MkdirAll(uploadDir, 0o755); err != nil {
		uploadDir = filepath.Join(os.TempDir(), "meshdesk_uploads")
		_ = os.MkdirAll(uploadDir, 0o755)
	}
	go pruneOldUploads(uploadDir)
	fileName := fmt.Sprintf("img_%d%s", time.Now().UnixMilli(), ext)
	fullPath := filepath.Join(uploadDir, fileName)
	if err := os.WriteFile(fullPath, raw, 0o600); err != nil {
		writePlainJSON(w, http.StatusInternalServerError, map[string]string{"error": "保存图片失败"})
		return
	}
	writeEncryptedJSON(w, r, http.StatusOK, map[string]any{
		"ok":       true,
		"path":     fullPath,
		"fileName": fileName,
		"size":     len(raw),
	})
}
