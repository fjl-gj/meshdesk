package discovery

import (
	"html"
	"path/filepath"
	"strings"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/store"
)

type ArtifactItem struct {
	Path      string    `json:"path"`
	Name      string    `json:"name"`
	Kind      string    `json:"kind"` // doc | image | video | file
	Size      int64     `json:"size"`
	UpdatedAt time.Time `json:"updatedAt"`
}

type SessionSummary struct {
	ProjectAccess      string    `json:"projectAccess,omitempty"`
	ID                 string    `json:"id"`
	ProviderID         string    `json:"providerId"`
	ProjectName        string    `json:"projectName"`
	ProjectKey         string    `json:"projectKey,omitempty"`
	ProjectOrder       *int      `json:"projectOrder,omitempty"`
	ThreadOrder        *int      `json:"threadOrder,omitempty"`
	Title              string    `json:"title"`
	Workdir            string    `json:"workdir"`
	Model              string    `json:"model,omitempty"`
	PermissionMode     string    `json:"permissionMode,omitempty"`
	WorktreeBranch     string    `json:"worktreeBranch,omitempty"`
	RunID              string    `json:"runId,omitempty"`
	Outcome            string    `json:"outcome,omitempty"`
	Running            bool      `json:"running,omitempty"`
	HasPendingApproval bool      `json:"hasPendingApproval,omitempty"`
	RemoteSessionID    string    `json:"remoteSessionId,omitempty"`
	OriginForm         string    `json:"originForm,omitempty"` // "" | "desktop" | "cli"
	Source             string    `json:"source"`               // local | bridge
	ArtifactCount      int       `json:"artifactCount"`
	UpdatedAt          time.Time `json:"updatedAt"`
}

type SessionDetail struct {
	SessionSummary
	Messages      []store.Message `json:"messages"`
	Artifacts     []ArtifactItem  `json:"artifacts"`
	TotalMessages int             `json:"totalMessages"`
	StartIndex    int             `json:"startIndex"`
	HasMore       bool            `json:"hasMore"`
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

func cleanText(s string) string {
	return strings.TrimSpace(html.UnescapeString(strings.ReplaceAll(s, "\r", "")))
}

func truncateTitle(s string, maxRunes int) string {
	s = cleanText(s)
	if idx := strings.Index(s, "\n"); idx >= 0 {
		s = strings.TrimSpace(s[:idx])
	}
	runes := []rune(s)
	if len(runes) <= maxRunes {
		return s
	}
	return string(runes[:maxRunes]) + "..."
}

func projectNameFromPath(dir string) string {
	dir = strings.TrimRight(strings.TrimSpace(dir), `/\`)
	if dir == "" {
		return "未分组"
	}
	base := filepath.Base(dir)
	if base == "" || base == "." || base == "/" || base == `\` {
		return "未分组"
	}
	return base
}
