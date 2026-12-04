package main

import (
	"encoding/json"
	"fmt"
	"net"
	"os"
	"strings"
)

type launchConfig struct {
	AllowDir   string `json:"allowDir"`
	ListenPort int    `json:"listenPort"`
}

func loadLaunchConfig(cfgPath string) launchConfig {
	raw, err := os.ReadFile(cfgPath)
	if err != nil {
		return launchConfig{}
	}
	var cfg launchConfig
	if json.Unmarshal(raw, &cfg) != nil {
		return launchConfig{}
	}
	cfg.AllowDir = strings.TrimSpace(cfg.AllowDir)
	return cfg
}

// tryBindPort verifies that loopback IPv4 is not shadowed by another local process
// (common on Windows when Clash/proxy holds 127.0.0.1:7890) before binding the actual address.
func tryBindPort(host string, port int) (net.Listener, error) {
	h := strings.TrimSpace(host)
	isWildcardV4 := h == "" || h == "0.0.0.0"
	if isWildcardV4 {
		probe, err := net.Listen("tcp4", fmt.Sprintf("127.0.0.1:%d", port))
		if err != nil {
			return nil, fmt.Errorf("127.0.0.1:%d occupied: %w", port, err)
		}
		_ = probe.Close()
		return net.Listen("tcp4", fmt.Sprintf("0.0.0.0:%d", port))
	}
	netType := "tcp"
	if ip := net.ParseIP(h); ip != nil && ip.To4() != nil {
		netType = "tcp4"
	}
	return net.Listen(netType, fmt.Sprintf("%s:%d", h, port))
}

func bindBridgeListener(host string, requestedPort int, explicitPort bool) (net.Listener, int, string, error) {
	if requestedPort <= 0 || requestedPort > 65535 {
		requestedPort = 7890
	}
	ln, err := tryBindPort(host, requestedPort)
	if err == nil {
		return ln, requestedPort, "", nil
	}
	if explicitPort {
		return nil, requestedPort, fmt.Sprintf("指定端口 %d 已被占用：%v", requestedPort, err), err
	}
	for candidate := requestedPort + 1; candidate <= requestedPort+20 && candidate <= 65535; candidate++ {
		if alt, altErr := tryBindPort(host, candidate); altErr == nil {
			notice := fmt.Sprintf("默认端口 %d 已被本机其他程序占用，已自动切换至 %d", requestedPort, candidate)
			return alt, candidate, notice, nil
		}
	}
	return nil, requestedPort, fmt.Sprintf("端口 %d-%d 均不可用：%v", requestedPort, requestedPort+20, err), err
}
