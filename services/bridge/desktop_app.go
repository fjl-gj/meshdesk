//go:build desktop

package main

import (
	"context"
	"fmt"
	"io/fs"
	"log"
	"net"
	"net/http"
	"runtime"
	"strings"
	"sync/atomic"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/server"
	"github.com/wailsapp/wails/v2"
	"github.com/wailsapp/wails/v2/pkg/options"
	"github.com/wailsapp/wails/v2/pkg/options/assetserver"
	"github.com/wailsapp/wails/v2/pkg/options/linux"
	wailsRuntime "github.com/wailsapp/wails/v2/pkg/runtime"
)

type DesktopApp struct {
	ctx      context.Context
	srv      *server.Server
	quitting atomic.Bool
}

func (a *DesktopApp) startup(ctx context.Context) {
	a.ctx = ctx
	startSystemTray(
		func() {
			if a.ctx != nil {
				wailsRuntime.WindowShow(a.ctx)
				wailsRuntime.WindowUnminimise(a.ctx)
			}
		},
		func() {
			a.QuitApp()
		},
	)
}

func (a *DesktopApp) PickDirectory() (string, error) {
	if a.ctx == nil {
		return "", nil
	}
	return wailsRuntime.OpenDirectoryDialog(a.ctx, wailsRuntime.OpenDialogOptions{
		Title: "选择允许访问的工作区目录",
	})
}

func (a *DesktopApp) GetPlatform() string {
	return runtime.GOOS
}

func (a *DesktopApp) GetLocalStreamInfo() map[string]any {
	if a.srv == nil {
		return map[string]any{"baseUrl": "", "token": ""}
	}
	return map[string]any{
		"baseUrl": fmt.Sprintf("http://127.0.0.1:%d", a.srv.ListenPort()),
		"token":   a.srv.LocalToken(),
	}
}

func (a *DesktopApp) GetAutoStart() bool {
	return getAutoStartEnabled()
}

func (a *DesktopApp) SetAutoStart(enable bool) error {
	return setAutoStartEnabled(enable)
}

func (a *DesktopApp) Minimize() {
	if a.ctx != nil {
		wailsRuntime.WindowMinimise(a.ctx)
	}
}

func (a *DesktopApp) ToggleMaximise() {
	if a.ctx != nil {
		wailsRuntime.WindowToggleMaximise(a.ctx)
	}
}

func (a *DesktopApp) HideToTray() {
	if a.ctx != nil {
		wailsRuntime.WindowHide(a.ctx)
	}
}

func (a *DesktopApp) QuitApp() {
	a.quitting.Store(true)
	provider.ShutdownAll()
	stopSystemTray()
	releaseSingleInstance()
	if a.ctx != nil {
		wailsRuntime.Quit(a.ctx)
	}
}

func (a *DesktopApp) OpenExternalURL(rawURL string) {
	u := strings.TrimSpace(rawURL)
	if a.ctx == nil || (!strings.HasPrefix(u, "https://") && !strings.HasPrefix(u, "http://")) {
		return
	}
	wailsRuntime.BrowserOpenURL(a.ctx, u)
}

func runBridgeHost(addr string, ln net.Listener, srv *server.Server, headless bool) {
	if headless {
		if ln != nil {
			log.Fatal(http.Serve(ln, srv))
		} else {
			log.Fatal(http.ListenAndServe(addr, srv))
		}
		return
	}
	srv.SetUpdatePrefix("MeshDesk")
	app := &DesktopApp{srv: srv}
	httpSrv := &http.Server{Addr: addr, Handler: srv}
	srv.SetShowWindowHandler(func() {
		if app.ctx != nil {
			wailsRuntime.WindowShow(app.ctx)
			wailsRuntime.WindowUnminimise(app.ctx)
		}
	})
	srv.SetBeforeRestartHandler(func() {
		provider.ShutdownAll()
		stopSystemTray()
		releaseSingleInstance()
		_ = httpSrv.Close()
	})
	go func() {
		var err error
		if ln != nil {
			err = httpSrv.Serve(ln)
		} else {
			err = httpSrv.ListenAndServe()
		}
		if err != nil && err != http.ErrServerClosed {
			log.Printf("[bridge] http listen warning: %v", err)
		}
	}()

	uiSub, err := fs.Sub(server.UIAssets(), "ui_assets")
	if err != nil {
		log.Fatalf("load ui assets failed: %v", err)
	}
	apiHandler := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if strings.HasPrefix(r.URL.Path, "/local/") || r.URL.Path == "/ui" {
			r2 := r.Clone(r.Context())
			r2.RemoteAddr = "127.0.0.1:0"
			r2.Host = "127.0.0.1"
			r2.Header.Set("X-MeshDesk-Local-Token", srv.LocalToken())
			srv.ServeHTTP(w, r2)
			return
		}
		http.NotFound(w, r)
	})

	var linuxOptions *linux.Options
	if runtime.GOOS == "linux" {
		icon, err := fs.ReadFile(uiSub, "favicon.png")
		if err != nil {
			log.Printf("load desktop icon: %v", err)
		}
		linuxOptions = &linux.Options{Icon: icon, WebviewGpuPolicy: linux.WebviewGpuPolicyNever}
	}

	err = wails.Run(&options.App{
		Linux:     linuxOptions,
		Title:     "MeshDesk",
		Width:     1080,
		Height:    720,
		MinWidth:  680,
		MinHeight: 500,
		Frameless: runtime.GOOS == "windows",
		AssetServer: &assetserver.Options{
			Assets:  uiSub,
			Handler: apiHandler,
		},
		BackgroundColour: &options.RGBA{R: 20, G: 21, B: 23, A: 255},
		OnStartup:        app.startup,
		OnBeforeClose: func(ctx context.Context) bool {
			if app.quitting.Load() || !hasSystemTray() {
				provider.ShutdownAll()
				stopSystemTray()
				releaseSingleInstance()
				return false
			}
			wailsRuntime.WindowHide(ctx)
			return true
		},
		Bind: []any{app},
	})
	if err != nil {
		log.Fatalf("desktop app error: %v", err)
	}
}
