package server

import (
	"context"
	"encoding/json"
	"net/http"
	"strings"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
)

func (s *Server) SetCustomACPPath(path string) {
	s.mu.Lock()
	s.customACPPath = strings.TrimSpace(path)
	s.mu.Unlock()
}

func (s *Server) handleLocalProviderStart(w http.ResponseWriter, r *http.Request) {
	var body struct {
		ID string `json:"id"`
	}
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
		writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid json"})
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), 25*time.Second)
	defer cancel()
	info, err := s.registry.StartProvider(ctx, strings.TrimSpace(body.ID))
	if err != nil {
		writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}
	writePlainJSON(w, http.StatusOK, map[string]any{"provider": info})
}

func (s *Server) handleLocalProviderStop(w http.ResponseWriter, r *http.Request) {
	var body struct {
		ID string `json:"id"`
	}
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
		writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid json"})
		return
	}
	stopped := s.registry.StopProvider(strings.TrimSpace(body.ID))
	writePlainJSON(w, http.StatusOK, map[string]any{"stopped": stopped})
}

func (s *Server) handleLocalProviderTerminal(w http.ResponseWriter, r *http.Request) {
	var body struct {
		ID string `json:"id"`
	}
	_ = json.NewDecoder(r.Body).Decode(&body)
	workdir := ""
	if dirs := s.getAllowedDirs(); len(dirs) > 0 {
		workdir = dirs[0]
	}
	if err := provider.OpenProviderTerminal(strings.TrimSpace(body.ID), workdir); err != nil {
		writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}
	writePlainJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func (s *Server) handleLocalListCustomACP(w http.ResponseWriter, r *http.Request) {
	s.mu.RLock()
	p := s.customACPPath
	s.mu.RUnlock()
	list := provider.LoadCustomACPAgentsFile(p)
	if list == nil {
		list = []provider.CustomACPAgentConfig{}
	}
	writePlainJSON(w, http.StatusOK, map[string]any{"agents": list})
}

func (s *Server) handleLocalSaveCustomACP(w http.ResponseWriter, r *http.Request) {
	var cfg provider.CustomACPAgentConfig
	if err := json.NewDecoder(r.Body).Decode(&cfg); err != nil {
		writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid json"})
		return
	}
	valid, err := provider.ValidateCustomACPAgent(cfg)
	if err != nil {
		writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}
	s.mu.RLock()
	p := s.customACPPath
	s.mu.RUnlock()
	if p == "" {
		writePlainJSON(w, http.StatusInternalServerError, map[string]string{"error": "custom ACP path not configured"})
		return
	}
	list := provider.LoadCustomACPAgentsFile(p)
	replaced := false
	for i := range list {
		if list[i].ID == valid.ID {
			list[i] = valid
			replaced = true
			break
		}
	}
	if !replaced {
		list = append(list, valid)
	}
	if err := provider.SaveCustomACPAgentsFile(p, list); err != nil {
		writePlainJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
		return
	}
	s.registry.Register(provider.NewCustomACPProvider(valid))
	writePlainJSON(w, http.StatusOK, map[string]any{"agent": valid, "providers": s.registry.ListInfo()})
}

func (s *Server) handleLocalDeleteCustomACP(w http.ResponseWriter, r *http.Request, id string) {
	id = strings.ToLower(strings.TrimSpace(id))
	s.mu.RLock()
	p := s.customACPPath
	s.mu.RUnlock()
	if p == "" {
		writePlainJSON(w, http.StatusInternalServerError, map[string]string{"error": "custom ACP path not configured"})
		return
	}
	list := provider.LoadCustomACPAgentsFile(p)
	next := make([]provider.CustomACPAgentConfig, 0, len(list))
	for _, item := range list {
		if item.ID != id {
			next = append(next, item)
		}
	}
	if err := provider.SaveCustomACPAgentsFile(p, next); err != nil {
		writePlainJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
		return
	}
	s.registry.Unregister(id)
	writePlainJSON(w, http.StatusOK, map[string]any{"deleted": true, "providers": s.registry.ListInfo()})
}

func (s *Server) handleLocalProviderPrefs(w http.ResponseWriter, r *http.Request) {
	var body struct {
		ID                string   `json:"id"`
		Disabled          bool     `json:"disabled"`
		BinaryPath        string   `json:"binaryPath"`
		PreferredRuntime  string   `json:"preferredRuntime"`
		DesktopBinaryPath string   `json:"desktopBinaryPath"`
		CLIBinaryPath     string   `json:"cliBinaryPath"`
		CustomModels      []string `json:"customModels"`
		DefaultModel      string   `json:"defaultModel"`
	}
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
		writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid json"})
		return
	}
	id := strings.ToLower(strings.TrimSpace(body.ID))
	if _, ok := s.registry.Get(id); !ok {
		writePlainJSON(w, http.StatusNotFound, map[string]string{"error": "unknown provider: " + id})
		return
	}
	prev := provider.GetProviderPref(id)
	saved, err := provider.SaveProviderPref(id, provider.ProviderPref{
		Disabled:          body.Disabled,
		BinaryPath:        body.BinaryPath,
		PreferredRuntime:  body.PreferredRuntime,
		DesktopBinaryPath: body.DesktopBinaryPath,
		CLIBinaryPath:     body.CLIBinaryPath,
		CustomModels:      body.CustomModels,
		DefaultModel:      body.DefaultModel,
	})
	if err != nil {
		writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}
	if prev.BinaryPath != saved.BinaryPath ||
		prev.DesktopBinaryPath != saved.DesktopBinaryPath ||
		prev.CLIBinaryPath != saved.CLIBinaryPath ||
		prev.PreferredRuntime != saved.PreferredRuntime {
		s.registry.StopProvider(id)
		provider.ClearBinaryCache()
	}
	writePlainJSON(w, http.StatusOK, map[string]any{
		"pref":      saved,
		"providers": s.registry.ListInfo(),
	})
}
