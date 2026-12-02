package discovery

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/procutil"
)

type ADBDevice struct {
	Serial      string `json:"serial"`
	State       string `json:"state"`
	Product     string `json:"product,omitempty"`
	Model       string `json:"model,omitempty"`
	Device      string `json:"device,omitempty"`
	TransportID string `json:"transportId,omitempty"`
}

var macRegex = regexp.MustCompile(`(?i)([0-9a-f]{2}[:-]){5}[0-9a-f]{2}`)

// LookupMACByIP checks the OS ARP table for a LAN client's hardware MAC address.
func LookupMACByIP(ip string) string {
	ip = strings.TrimSpace(ip)
	if ip == "" || ip == "127.0.0.1" || ip == "::1" || strings.Contains(ip, ":") {
		return ""
	}
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	out, err := procutil.HideWindow(exec.CommandContext(ctx, "arp", "-a")).Output()
	if err != nil {
		return ""
	}
	for _, line := range strings.Split(string(out), "\n") {
		if !strings.Contains(line, ip) {
			continue
		}
		fields := strings.Fields(line)
		matchedIP := false
		for _, f := range fields {
			if strings.Trim(f, "()") == ip {
				matchedIP = true
				break
			}
		}
		if !matchedIP {
			continue
		}
		if m := macRegex.FindString(line); m != "" {
			mac := strings.ToUpper(strings.ReplaceAll(m, "-", ":"))
			if mac != "FF:FF:FF:FF:FF:FF" && mac != "00:00:00:00:00:00" {
				return mac
			}
		}
	}
	return ""
}

func findADBBinary() string {
	if p, err := exec.LookPath("adb"); err == nil {
		return p
	}
	var cands []string
	if runtime.GOOS == "windows" {
		localApp := os.Getenv("LOCALAPPDATA")
		cands = append(cands,
			`D:\sys_install\Android\Sdk\platform-tools\adb.exe`,
			filepath.Join(localApp, "Android", "Sdk", "platform-tools", "adb.exe"),
		)
	} else {
		home, _ := os.UserHomeDir()
		cands = append(cands,
			filepath.Join(home, "Android", "Sdk", "platform-tools", "adb"),
			filepath.Join(home, "Library", "Android", "sdk", "platform-tools", "adb"),
		)
	}
	for _, p := range cands {
		if p != "" {
			if _, err := os.Stat(p); err == nil {
				return p
			}
		}
	}
	return ""
}

// ListADBDevices returns USB/wireless ADB devices via `adb devices -l`.
func ListADBDevices() []ADBDevice {
	bin := findADBBinary()
	if bin == "" {
		return nil
	}
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	out, err := procutil.HideWindow(exec.CommandContext(ctx, bin, "devices", "-l")).Output()
	if err != nil {
		return nil
	}
	var list []ADBDevice
	for _, line := range strings.Split(string(out), "\n") {
		line = strings.TrimSpace(line)
		if line == "" || strings.HasPrefix(line, "List of devices") || strings.HasPrefix(line, "*") {
			continue
		}
		fields := strings.Fields(line)
		if len(fields) < 2 {
			continue
		}
		d := ADBDevice{Serial: fields[0], State: fields[1]}
		for _, tok := range fields[2:] {
			kv := strings.SplitN(tok, ":", 2)
			if len(kv) != 2 {
				continue
			}
			switch kv[0] {
			case "product":
				d.Product = kv[1]
			case "model":
				d.Model = kv[1]
			case "device":
				d.Device = kv[1]
			case "transport_id":
				d.TransportID = kv[1]
			}
		}
		list = append(list, d)
	}
	return list
}
