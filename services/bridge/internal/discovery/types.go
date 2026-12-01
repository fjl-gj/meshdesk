package discovery

import (
	"path/filepath"
	"strings"
	"time"

	"github.com/chrisfang/antigravity-remote-bridge/internal/store"
)

type ArtifactItem struct {
	Path      string    `json:"path"` // relative path inside session dir
	Name      string    `json:"name"`
	Kind      string    `json:"kind"` // doc | image | video | file
	Size      int64     `json:"size"`
	UpdatedAt time.Time `json:"updatedAt"`
}

type SessionSummary struct {
	ID              string    `json:"id"`
	ProviderID      string    `json:"providerId"`
	Title           string    `json:"title"`
	Workdir         string    `json:"workdir"`
	RemoteSessionID string    `json:"remoteSessionId,omitempty"`
	Source          string    `json:"source"` // local | bridge
	ArtifactCount   int       `json:"artifactCount"`
	UpdatedAt       time.Time `json:"updatedAt"`
}

type SessionDetail struct {
	SessionSummary
	Messages  []store.Message `json:"messages"`
	Artifacts []ArtifactItem  `json:"artifacts"`
}

func classifyArtifact(name string) string {
	switch strings.ToLower(filepath.Ext(name)) {
	case ".md", ".txt", ".json", ".yaml", ".yml", ".log", ".csv":
		return "doc"
	case ".png", ".jpg", ".jpeg", ".webp", ".gif":
		return "image"
	case ".mp4", ".mov", ".webm", ".mkv":
		return "video"
	default:
		return "file"
	}
}

func truncateTitle(s string, maxRunes int) string {
	s = strings.TrimSpace(strings.ReplaceAll(s, "\r", ""))
	if idx := strings.Index(s, "\n"); idx >= 0 {
		s = strings.TrimSpace(s[:idx])
	}
	runes := []rune(s)
	if len(runes) <= maxRunes {
		return s
	}
	return string(runes[:maxRunes]) + "..."
}
