package provider

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"sync"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/store"
)

var (
	handoffMu   sync.RWMutex
	handoffData map[string]string // ideConvID -> cliConvID
)

func handoffFilePath() string {
	home, _ := os.UserHomeDir()
	if home == "" {
		return ""
	}
	return filepath.Join(home, ".meshdesk", "agy_handoff.json")
}

func loadHandoffLocked() {
	if handoffData != nil {
		return
	}
	handoffData = make(map[string]string)
	p := handoffFilePath()
	if p == "" {
		return
	}
	raw, err := os.ReadFile(p)
	if err != nil {
		return
	}
	_ = json.Unmarshal(raw, &handoffData)
}

func saveHandoffLocked() {
	p := handoffFilePath()
	if p == "" {
		return
	}
	_ = os.MkdirAll(filepath.Dir(p), 0o700)
	if raw, err := json.MarshalIndent(handoffData, "", "  "); err == nil {
		_ = os.WriteFile(p, raw, 0o600)
	}
}

// GetAgyHandoffID returns the mapped CLI conversation ID for a desktop IDE conversation.
func GetAgyHandoffID(ideID string) string {
	if strings.TrimSpace(ideID) == "" {
		return ""
	}
	handoffMu.Lock()
	defer handoffMu.Unlock()
	loadHandoffLocked()
	return handoffData[ideID]
}

// SetAgyHandoffID persists the mapping from a desktop IDE conversation ID to a CLI handoff ID.
func SetAgyHandoffID(ideID, cliID string) {
	ideID = strings.TrimSpace(ideID)
	cliID = strings.TrimSpace(cliID)
	if ideID == "" || cliID == "" || ideID == cliID {
		return
	}
	handoffMu.Lock()
	defer handoffMu.Unlock()
	loadHandoffLocked()
	handoffData[ideID] = cliID
	saveHandoffLocked()
}

// IsAgyHandoffChild reports whether cliID is a shadow CLI handoff created for a desktop session.
func IsAgyHandoffChild(cliID string) bool {
	if strings.TrimSpace(cliID) == "" {
		return false
	}
	handoffMu.Lock()
	defer handoffMu.Unlock()
	loadHandoffLocked()
	for _, v := range handoffData {
		if v == cliID {
			return true
		}
	}
	return false
}

// BuildHandoffPrompt injects recent history snippets when handing off a desktop IDE session to agy CLI.
func BuildHandoffPrompt(history []store.Message, newPrompt string) string {
	if len(history) == 0 {
		return newPrompt
	}
	start := len(history) - 6
	if start < 0 {
		start = 0
	}
	var sb strings.Builder
	sb.WriteString("【以下为同一工作区桌面端历史对话最近摘要，请基于此上下文继续处理用户的新请求】\n")
	for _, m := range history[start:] {
		txt := strings.TrimSpace(m.Content)
		if txt == "" {
			continue
		}
		runes := []rune(txt)
		if len(runes) > 420 {
			txt = string(runes[:420]) + "..."
		}
		role := "用户"
		if m.Role != "user" {
			role = "助手"
		}
		sb.WriteString(role)
		sb.WriteString(": ")
		sb.WriteString(txt)
		sb.WriteString("\n")
	}
	sb.WriteString("\n【用户新请求】\n")
	sb.WriteString(newPrompt)
	return sb.String()
}
