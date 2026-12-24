package main

import (
	"bufio"
	"flag"
	"fmt"
	"log"
	"net"
	"net/url"
	"os"
	"os/signal"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/keepawake"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/relayclient"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/security"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/server"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/store"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/updater"
)

var bridgeVersion = "0.12.37"

func main() {
	hostname, _ := os.Hostname()
	cwd, _ := os.Getwd()

	port := flag.Int("port", 7890, "HTTP listen port")
	host := flag.String("host", "0.0.0.0", "HTTP listen host")
	name := flag.String("name", hostname, "Device display name")
	publicURL := flag.String("public-url", "", "Public HTTPS tunnel URL (optional)")
	relayURL := flag.String("relay", "", "Zero-knowledge relay URL (e.g. http://203.0.113.10:19443)")
	relaySecret := flag.String("relay-secret", os.Getenv("MESHDESK_RELAY_SECRET"), "Relay registration secret")
	nodeID := flag.String("node", "", "Node ID on relay server (default: hostname + bridge key fingerprint)")
	allowDirs := flag.String("allow-dir", "", "Comma-separated allowed workspace directories")
	headless := flag.Bool("headless", false, "Run without desktop GUI window")
	listDevs := flag.Bool("list-devices", false, "List paired devices and exit")
	revokeID := flag.String("revoke", "", "Revoke a paired device ID and exit")
	doUpdate := flag.Bool("update", false, "Download and apply latest GitHub Release")
	ghProxy := flag.String("gh-proxy", os.Getenv("GH_PROXY"), "Optional GitHub mirror prefix (e.g. https://gh-proxy.org/)")
	flag.Parse()

	explicitPort := false
	explicitRelay := false
	flag.Visit(func(f *flag.Flag) {
		if f.Name == "port" {
			explicitPort = true
		}
		if f.Name == "relay" {
			explicitRelay = true
		}
	})

	if *doUpdate {
		tag, err := updater.SelfUpdate("meshdesk-bridge", bridgeVersion, *ghProxy)
		if err != nil {
			log.Fatalf("update failed: %v", err)
		}
		fmt.Printf("更新完成 (%s)！请重新启动程序。\n", tag)
		return
	}

	home, _ := os.UserHomeDir()
	dataDir := filepath.Join(home, ".meshdesk")
	_, configErr := os.Stat(dataDir)
	firstInstall := os.IsNotExist(configErr)
	setupBridgeLogging(dataDir)
	log.Printf("[bridge] starting v%s pid=%d", bridgeVersion, os.Getpid())
	launchCfgPath := filepath.Join(dataDir, "launch.json")
	savedCfg := loadLaunchConfig(launchCfgPath)
	listenPort := *port
	if !explicitPort && savedCfg.ListenPort >= 1024 && savedCfg.ListenPort <= 65535 {
		listenPort = savedCfg.ListenPort
	}

	if !*headless && !*listDevs && *revokeID == "" {
		if !acquireSingleInstance(fmt.Sprintf("%s:%d", *host, listenPort)) {
			return
		}
	}

	auth, err := security.NewAuthManager(dataDir)
	if err != nil {
		log.Fatalf("init auth failed: %v", err)
	}
	if *listDevs {
		for _, d := range auth.ListDevices() {
			fmt.Printf("%s\t%s\tpaired=%s\n", d.ID, d.Name, d.PairedAt.Format(time.RFC3339))
		}
		return
	}
	if *revokeID != "" {
		if auth.Revoke(*revokeID) {
			fmt.Printf("已吊销设备授权: %s\n", *revokeID)
		} else {
			fmt.Printf("未找到设备: %s\n", *revokeID)
		}
		return
	}

	rawAllow := strings.TrimSpace(*allowDirs)
	if rawAllow == "" {
		rawAllow = savedCfg.AllowDir
	}
	if rawAllow == "" {
		rawAllow = cwd
	}
	allowed := parseAllowedDirs(rawAllow, cwd)
	st, err := store.NewSessionStore(filepath.Join(dataDir, "sessions.json"))
	if err != nil {
		log.Fatalf("init store failed: %v", err)
	}
	reg := provider.NewRegistry(
		provider.NewAntigravityProvider(),
		provider.NewCodexProvider(),
		provider.NewDshProvider(),
		provider.NewWorkBuddyProvider(),
		provider.NewClaudeProvider(),
		provider.NewOpenCodeProvider(),
	)
	customACPPath := filepath.Join(dataDir, "acp-agents.json")
	for _, cfg := range provider.LoadCustomACPAgentsFile(customACPPath) {
		reg.Register(provider.NewCustomACPProvider(cfg))
	}
	provider.StartDaemons(reg)

	effectiveNodeID := strings.TrimSpace(*nodeID)
	if effectiveNodeID == "" {
		effectiveNodeID = deriveDefaultNodeID(hostname, auth.PublicKeyB64())
	}
	rStore := store.NewRelayStore(filepath.Join(dataDir, "relays.json"))
	if !explicitRelay {
		rStore.SeedDefault(*relayURL, *relaySecret, effectiveNodeID)
	}
	activeURL, activeSec, activeNode := strings.TrimSpace(*relayURL), strings.TrimSpace(*relaySecret), effectiveNodeID
	if !explicitRelay {
		if prof, ok := rStore.Active(); ok {
			activeURL, activeSec = prof.URL, prof.Secret
			if prof.NodeID != "" {
				activeNode = prof.NodeID
			}
		}
	}

	ln, actualPort, portNotice, bindErr := bindBridgeListener(*host, listenPort, explicitPort)
	if bindErr != nil && *headless {
		log.Fatalf("listen failed: %v", bindErr)
	}
	if portNotice != "" {
		log.Printf("[bridge] %s", portNotice)
	}

	srv := server.New(*name, allowed, bridgeVersion, auth, reg, st)
	srv.SetListenPort(actualPort)
	srv.SetPortNotice(portNotice)
	srv.SetCustomACPPath(customACPPath)
	srv.SetGatewayDataDir(dataDir)
	if firstInstall {
		if err := srv.InitializeSessionDefaults(); err != nil {
			log.Print("MeshDesk: 未能初始化会话范围，请在设置中选择")
		}
	}
	srv.InitTelegramBot(dataDir)
	defer srv.StopTelegramBot()
	srv.InitWeixinBot(dataDir)
	defer srv.StopWeixinBot()
	srv.SetRelayConfig(activeURL, activeSec)
	relayMgr := relayclient.NewManager(srv)
	srv.SetRelayManager(relayMgr, rStore, activeNode, launchCfgPath)
	SetTrayPowerWakeHandler(func() { relayMgr.ForceReconnect("WM_POWERBROADCAST") })
	srv.ApplySavedKeepAwake()
	defer keepawake.SetEnabled(false)
	addr := fmt.Sprintf("%s:%d", *host, actualPort)

	srv.SetPairURIBuilder(func(mode, rURL, nID string) (string, time.Time) {
		pub := strings.TrimSpace(*publicURL)
		if mode == "lan" {
			pub = ""
		} else if pub == "" && strings.TrimSpace(rURL) != "" {
			pub = strings.TrimRight(strings.TrimSpace(rURL), "/") + "/r/" + strings.TrimSpace(nID)
		}
		return buildPairURI(auth, pub, actualPort, *name)
	})
	if activeURL != "" {
		relayMgr.Apply(activeURL, activeSec, activeNode)
	}

	effectivePub := strings.TrimSpace(*publicURL)
	if effectivePub == "" && activeURL != "" {
		effectivePub = strings.TrimRight(activeURL, "/") + "/r/" + activeNode
	}

	printBanner(addr, actualPort, *name, allowed, reg.ListInfo())
	printPairURI(auth, effectivePub, actualPort, *name)

	go func() {
		sc := bufio.NewScanner(os.Stdin)
		for sc.Scan() {
			printPairURI(auth, effectivePub, actualPort, *name)
		}
	}()

	go func() {
		sigCh := make(chan os.Signal, 1)
		signal.Notify(sigCh, os.Interrupt, syscall.SIGTERM)
		<-sigCh
		provider.ShutdownAll()
		os.Exit(0)
	}()

	runBridgeHost(addr, ln, srv, *headless)
}

func printBanner(addr string, port int, name string, allowed []string, provs []provider.ProviderInfo) {
	fmt.Println("==============================================")
	fmt.Printf("  MeshDesk E2EE Bridge v%s\n", bridgeVersion)
	fmt.Println("==============================================")
	fmt.Printf("  Listen    : http://%s\n", addr)
	fmt.Printf("  Local UI  : http://127.0.0.1:%d/ui\n", port)
	fmt.Printf("  Device    : %s\n", name)
	fmt.Printf("  Whitelist : %s\n", strings.Join(allowed, ", "))
	fmt.Println("  Providers :")
	for _, info := range provs {
		mark := "[OFF]"
		if info.Available {
			mark = "[OK ]"
		}
		fmt.Printf("    %s %-16s %s\n", mark, info.Name, info.Version)
	}
	fmt.Println("----------------------------------------------")
}

func buildPairURI(auth *security.AuthManager, publicURL string, port int, name string) (string, time.Time) {
	code, exp := auth.IssuePairCode(2 * time.Minute)
	q := url.Values{}
	q.Set("code", code)
	q.Set("pub", auth.PublicKeyB64())
	q.Set("name", name)

	var uri string
	if strings.TrimSpace(publicURL) != "" {
		if u, err := url.Parse(strings.TrimSpace(publicURL)); err == nil && u.Host != "" {
			if u.Scheme == "https" {
				q.Set("tls", "1")
			} else {
				q.Set("tls", "0")
			}
			cleanPath := strings.TrimRight(u.Path, "/")
			uri = fmt.Sprintf("meshdesk-pair://%s%s?%s", u.Host, cleanPath, q.Encode())
		}
	}
	if uri == "" {
		q.Set("tls", "0")
		uri = fmt.Sprintf("meshdesk-pair://%s:%d?%s", detectLanIP(), port, q.Encode())
	}
	return uri, exp
}

func printPairURI(auth *security.AuthManager, publicURL string, port int, name string) {
	uri, exp := buildPairURI(auth, publicURL, port, name)
	fmt.Printf("  [一次性配对链接 - 有效期至 %s - 按回车可刷新]\n  %s\n", exp.Format("15:04:05"), uri)
	fmt.Println("==============================================")
}

func parseAllowedDirs(raw, fallback string) []string {
	var out []string
	for _, part := range strings.Split(raw, ",") {
		if p := strings.TrimSpace(part); p != "" {
			if abs, err := filepath.Abs(p); err == nil {
				out = append(out, abs)
			}
		}
	}
	if len(out) == 0 {
		abs, _ := filepath.Abs(fallback)
		out = append(out, abs)
	}
	return out
}

func detectLanIP() string {
	ifaces, _ := net.Interfaces()
	var fallback string
	for _, iface := range ifaces {
		if iface.Flags&net.FlagUp == 0 || iface.Flags&net.FlagLoopback != 0 {
			continue
		}
		lname := strings.ToLower(iface.Name)
		if strings.Contains(lname, "clash") || strings.Contains(lname, "mihomo") ||
			strings.Contains(lname, "tun") || strings.Contains(lname, "vethernet") ||
			strings.Contains(lname, "wsl") || strings.Contains(lname, "docker") {
			continue
		}
		addrs, _ := iface.Addrs()
		for _, a := range addrs {
			ipnet, ok := a.(*net.IPNet)
			if !ok || ipnet.IP.IsLoopback() {
				continue
			}
			v4 := ipnet.IP.To4()
			if v4 == nil {
				continue
			}
			// Skip Clash/proxy Fake-IP (198.18.0.0/15) and link-local (169.254.0.0/16).
			if (v4[0] == 198 && (v4[1] == 18 || v4[1] == 19)) || (v4[0] == 169 && v4[1] == 254) {
				continue
			}
			if v4[0] == 192 && v4[1] == 168 {
				return v4.String()
			}
			if fallback == "" && (v4[0] == 10 || (v4[0] == 172 && v4[1] >= 16 && v4[1] <= 31)) {
				fallback = v4.String()
			}
		}
	}
	if fallback != "" {
		return fallback
	}
	return "127.0.0.1"
}
