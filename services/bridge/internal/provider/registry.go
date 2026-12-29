package provider

import (
	"context"
	"fmt"
	"os"
	"runtime"
	"sort"
	"strings"
	"sync"
	"time"
)

// ACPManagedProvider is implemented by providers backed by a persistent ACP client.
type ACPManagedProvider interface {
	ACPClient() (*agyACPClient, error)
}

// Registry stores all registered AgentProvider implementations with thread-safe
// runtime lifecycle control (lazy spawn, manual start/stop, hot custom ACP).
type Registry struct {
	mu        sync.RWMutex
	providers map[string]AgentProvider
}

func NewRegistry(list ...AgentProvider) *Registry {
	RefreshProcessPath()
	m := make(map[string]AgentProvider, len(list))
	for _, p := range list {
		m[p.ID()] = p
	}
	return &Registry{providers: m}
}

func (r *Registry) Register(p AgentProvider) {
	if p == nil || p.ID() == "" {
		return
	}
	r.mu.Lock()
	r.providers[p.ID()] = p
	r.mu.Unlock()
}

func (r *Registry) Unregister(id string) {
	stopACPClientByProvider(id)
	r.mu.Lock()
	delete(r.providers, id)
	r.mu.Unlock()
}

func (r *Registry) Get(id string) (AgentProvider, bool) {
	r.mu.RLock()
	p, ok := r.providers[id]
	r.mu.RUnlock()
	return p, ok
}

func (r *Registry) ListInfo() []ProviderInfo {
	r.mu.RLock()
	list := make([]AgentProvider, 0, len(r.providers))
	for _, p := range r.providers {
		list = append(list, p)
	}
	r.mu.RUnlock()

	out := make([]ProviderInfo, 0, len(list))
	for _, p := range list {
		info := p.Info()
		if info.Protocol == "" {
			switch info.ID {
			case "antigravity", "dsh", "workbuddy":
				info.Protocol = "acp"
			case "codex":
				info.Protocol = "app-server"
			default:
				info.Protocol = "cli"
			}
		}
		if info.ID == "codex" {
			info.Running, info.PID = codexRuntimeStatus()
		} else {
			info.Running, info.PID = acpRuntimeStatus(info.ID)
		}
		pref := GetProviderPref(info.ID)
		info.Disabled = pref.Disabled
		info.CustomBinaryPath = pref.BinaryPath
		info.PreferredRuntime = pref.PreferredRuntime
		info.DesktopBinaryPath = pref.DesktopBinaryPath
		info.CLIBinaryPath = pref.CLIBinaryPath
		info.CustomModels = pref.CustomModels
		info.DefaultModel = pref.DefaultModel
		desktopRT, cliRT := detectProviderRuntimes(info.ID, info, pref)
		info.DesktopRuntime = desktopRT
		info.CLIRuntime = cliRT
		if selBin, selVer, _ := selectActiveRuntime(info.ID, "", pref.PreferredRuntime, desktopRT, cliRT); selBin != "" {
			info.BinaryPath = selBin
			info.Available = true
			if selVer != "" {
				info.Version = selVer
			}
		}
		if pref.BinaryPath != "" {
			if st, err := os.Stat(pref.BinaryPath); err == nil && !st.IsDir() {
				info.BinaryPath = pref.BinaryPath
				info.Available = true
				if info.Version == "" {
					info.Version = probeCustomBinaryVersion(pref.BinaryPath)
				}
			}
		}
		if len(pref.CustomModels) > 0 {
			seen := make(map[string]bool, len(info.Models))
			for _, m := range info.Models {
				seen[strings.ToLower(strings.TrimSpace(m.ID))] = true
			}
			for _, cm := range pref.CustomModels {
				key := strings.ToLower(strings.TrimSpace(cm))
				if key != "" && !seen[key] {
					seen[key] = true
					info.Models = append(info.Models, ModelOption{ID: cm, Name: cm})
				}
			}
		}
		info.CleanVersion = NormalizeSemver(info.Version)
		info.HasCLI = cliRT.Available
		info.HasDesktop = desktopRT.Available
		if !info.HasCLI && !info.HasDesktop {
			info.HasCLI, info.HasDesktop = detectProviderForms(info.ID, info.BinaryPath, info.Available)
		}
		if spec, ok := LookupInstallSpec(info.ID); ok {
			info.InstallMethod = spec.InstallMethod
			info.PackageName = spec.PackageName
			info.Homepage = spec.Homepage
			info.InstallHint = spec.InstallHint
			info.LoginHint = spec.LoginHint
			info.DesktopInstallable = runtime.GOOS == "windows" && (spec.DesktopWingetID != "" || spec.DesktopFeedURL != "")
		}
		out = append(out, info)
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].Available != out[j].Available {
			return out[i].Available
		}
		return out[i].ID < out[j].ID
	})
	return out
}

// ListEnabledInfo returns only enabled providers for remote mobile/web pickers.
func (r *Registry) ListEnabledInfo() []ProviderInfo {
	all := r.ListInfo()
	out := make([]ProviderInfo, 0, len(all))
	for _, item := range all {
		if !item.Disabled {
			out = append(out, item)
		}
	}
	return out
}

// StartProvider explicitly starts and pins a persistent provider daemon (user-initiated).
func (r *Registry) StartProvider(ctx context.Context, id string) (ProviderInfo, error) {
	p, ok := r.Get(id)
	if !ok {
		return ProviderInfo{}, fmt.Errorf("unknown provider: %s", id)
	}
	info := p.Info()
	if resolved := resolveProviderExecBinary(id, info, ""); resolved != "" {
		info.BinaryPath = resolved
		info.Available = true
	}
	if !info.Available || info.BinaryPath == "" {
		return info, fmt.Errorf("provider %s is not installed on this computer", id)
	}
	switch id {
	case "codex":
		if err := getCodexAppServerClient(info.BinaryPath).ensureStarted(ctx); err != nil {
			return info, err
		}
	case "antigravity":
		appDataDir := resolveAntigravityAppDataDir("", GetProviderPref(id).PreferredRuntime)
		c := getAgyACPClient(info.BinaryPath, appDataDir)
		if err := c.ensureStarted(ctx); err != nil {
			return info, err
		}
		c.setPinned(true)
	case "dsh":
		if syncDshHostAccount() {
			stopACPClientByProvider("dsh")
		}
		c := getDshACPClient(info.BinaryPath)
		if err := c.ensureStarted(ctx); err != nil {
			return info, formatDshError(err)
		}
		c.setPinned(true)
	default:
		if mp, ok := p.(ACPManagedProvider); ok {
			c, err := mp.ACPClient()
			if err != nil {
				return info, err
			}
			if err := c.ensureStarted(ctx); err != nil {
				return info, err
			}
			c.setPinned(true)
		} else {
			return info, fmt.Errorf("provider %s runs on demand per turn and has no daemon", id)
		}
	}
	for _, item := range r.ListInfo() {
		if item.ID == id {
			return item, nil
		}
	}
	return info, nil
}

// StopProvider stops a running persistent provider daemon and frees memory.
func (r *Registry) StopProvider(id string) bool {
	if id == "codex" {
		running, _ := codexRuntimeStatus()
		shutdownCodexAppServer()
		return running
	}
	return stopACPClientByProvider(id)
}

func (r *Registry) WarmSession(providerID, remoteSessionID, workdir, originForm string) {
	if strings.TrimSpace(remoteSessionID) == "" {
		return
	}
	p, ok := r.Get(providerID)
	if !ok {
		return
	}
	info := p.Info()
	bin := resolveProviderExecBinary(providerID, info, originForm)
	if bin == "" {
		return
	}
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	switch providerID {
	case "antigravity":
		if NormalizePreferredRuntime(originForm) == "" {
			return
		}
		appDataDir := resolveAntigravityAppDataDir(originForm, GetProviderPref(providerID).PreferredRuntime)
		getAgyACPClient(bin, appDataDir).warmSession(ctx, remoteSessionID, workdir)
	case "dsh":
		getDshACPClient(bin).warmSession(ctx, remoteSessionID, workdir)
	default:
		if mp, ok := p.(ACPManagedProvider); ok {
			if c, err := mp.ACPClient(); err == nil {
				c.warmSession(ctx, remoteSessionID, workdir)
			}
		}
	}
}
