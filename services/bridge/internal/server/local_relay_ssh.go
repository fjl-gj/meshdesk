package server

import (
	"bytes"
	"crypto/ed25519"
	"crypto/rand"
	"encoding/json"
	"encoding/pem"
	"fmt"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/store"
	"golang.org/x/crypto/ssh"
)

type relaySSHTarget struct {
	Host      string
	Port      int
	User      string
	KeyPath   string
	RelayPort string
	Secret    string
	GhProxy   string
}

func resolveRelaySSHTarget(prof store.RelayProfile, hostOverride, userOverride, keyOverride string, portOverride int) (relaySSHTarget, error) {
	host := strings.TrimSpace(hostOverride)
	if host == "" {
		host = strings.TrimSpace(prof.SSHHost)
	}
	relayPort := "9443"
	if parsed, err := url.Parse(strings.TrimSpace(prof.URL)); err == nil && parsed.Host != "" {
		if host == "" {
			host = parsed.Hostname()
		}
		if p := parsed.Port(); p != "" {
			relayPort = p
		} else if parsed.Scheme == "https" {
			relayPort = "443"
		}
	}
	if host == "" {
		return relaySSHTarget{}, fmt.Errorf("未提供 SSH 主机地址，请先填写中继地址或 SSH 主机 IP")
	}
	port := portOverride
	if port <= 0 {
		port = prof.SSHPort
	}
	if port <= 0 {
		port = 22
	}
	user := strings.TrimSpace(userOverride)
	if user == "" {
		user = strings.TrimSpace(prof.SSHUser)
	}
	if user == "" {
		user = "root"
	}
	keyPath := strings.TrimSpace(keyOverride)
	if keyPath == "" {
		keyPath = strings.TrimSpace(prof.SSHKeyPath)
	}
	if keyPath == "" {
		keyPath = detectDefaultSSHPrivateKey()
	}
	ghProxy := strings.TrimSpace(prof.GhProxy)
	if ghProxy == "" {
		ghProxy = "https://gh-proxy.org/"
	}
	return relaySSHTarget{
		Host:      host,
		Port:      port,
		User:      user,
		KeyPath:   expandHomePath(keyPath),
		RelayPort: relayPort,
		Secret:    strings.TrimSpace(prof.Secret),
		GhProxy:   ghProxy,
	}, nil
}

func expandHomePath(p string) string {
	p = strings.TrimSpace(p)
	if p == "" || !strings.HasPrefix(p, "~") {
		return p
	}
	home, err := os.UserHomeDir()
	if err != nil || home == "" {
		return p
	}
	if p == "~" {
		return home
	}
	if strings.HasPrefix(p, "~/") || strings.HasPrefix(p, `~\`) {
		return filepath.Join(home, p[2:])
	}
	return p
}

func detectDefaultSSHPrivateKey() string {
	home, err := os.UserHomeDir()
	if err != nil || home == "" {
		return ""
	}
	for _, name := range []string{"id_ed25519", "id_rsa", "id_ecdsa"} {
		cand := filepath.Join(home, ".ssh", name)
		if st, err := os.Stat(cand); err == nil && !st.IsDir() {
			return cand
		}
	}
	return filepath.Join(home, ".ssh", "id_ed25519")
}

func readLocalSSHPubKey(privPath string) (pubLine, fingerprint, resolvedPriv, resolvedPub string, exists bool) {
	resolvedPriv = expandHomePath(privPath)
	if resolvedPriv == "" {
		resolvedPriv = detectDefaultSSHPrivateKey()
	}
	if resolvedPriv == "" {
		return "", "", "", "", false
	}
	resolvedPub = resolvedPriv + ".pub"
	raw, err := os.ReadFile(resolvedPub)
	if err == nil {
		line := strings.TrimSpace(string(raw))
		if pk, _, _, _, perr := ssh.ParseAuthorizedKey([]byte(line)); perr == nil {
			return line, ssh.FingerprintSHA256(pk), resolvedPriv, resolvedPub, true
		}
	}
	// Fallback: derive public key from existing private key if .pub is missing.
	if privRaw, err := os.ReadFile(resolvedPriv); err == nil {
		if signer, serr := ssh.ParsePrivateKey(privRaw); serr == nil {
			pk := signer.PublicKey()
			line := strings.TrimSpace(string(ssh.MarshalAuthorizedKey(pk)))
			return line, ssh.FingerprintSHA256(pk), resolvedPriv, resolvedPub, true
		}
	}
	return "", "", resolvedPriv, resolvedPub, false
}

func generateLocalEd25519Key(privPath string) (pubLine, fingerprint, resolvedPriv, resolvedPub string, err error) {
	resolvedPriv = expandHomePath(privPath)
	if resolvedPriv == "" {
		home, herr := os.UserHomeDir()
		if herr != nil || home == "" {
			return "", "", "", "", fmt.Errorf("无法定位用户主目录")
		}
		resolvedPriv = filepath.Join(home, ".ssh", "id_ed25519")
	}
	resolvedPub = resolvedPriv + ".pub"
	if _, statErr := os.Stat(resolvedPriv); statErr == nil {
		line, fp, rp, rpub, ok := readLocalSSHPubKey(resolvedPriv)
		if ok {
			return line, fp, rp, rpub, nil
		}
	}
	pub, priv, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		return "", "", "", "", err
	}
	pemBlock, err := ssh.MarshalPrivateKey(priv, "meshdesk-relay")
	if err != nil {
		return "", "", "", "", err
	}
	sshPub, err := ssh.NewPublicKey(pub)
	if err != nil {
		return "", "", "", "", err
	}
	if err := os.MkdirAll(filepath.Dir(resolvedPriv), 0o700); err != nil {
		return "", "", "", "", err
	}
	if err := os.WriteFile(resolvedPriv, pem.EncodeToMemory(pemBlock), 0o600); err != nil {
		return "", "", "", "", err
	}
	pubLine = strings.TrimSpace(string(ssh.MarshalAuthorizedKey(sshPub))) + " meshdesk"
	if err := os.WriteFile(resolvedPub, []byte(pubLine+"\n"), 0o644); err != nil {
		return "", "", "", "", err
	}
	return pubLine, ssh.FingerprintSHA256(sshPub), resolvedPriv, resolvedPub, nil
}

func shellSingleQuote(s string) string {
	return "'" + strings.ReplaceAll(s, "'", `'\''`) + "'"
}

func buildRelaySSHCommand(action string, t relaySSHTarget) (string, error) {
	switch strings.ToLower(strings.TrimSpace(action)) {
	case "test":
		return `echo "SSH 免密握手成功: $(whoami)@$(hostname) · $(uname -sr)"`, nil
	case "status":
		return `systemctl status meshdesk-relay --no-pager -l 2>&1 || true; echo "--- LISTEN ---"; (ss -tlnp 2>/dev/null || netstat -tlnp 2>/dev/null || true) | grep -E "meshdesk|:` + t.RelayPort + `\b" || true`, nil
	case "logs":
		return `journalctl -u meshdesk-relay -n 80 --no-pager 2>&1 || tail -n 80 /var/log/meshdesk-relay.log 2>&1 || echo "未找到 meshdesk-relay 日志"`, nil
	case "restart":
		return `sudo -n systemctl restart meshdesk-relay 2>&1 || systemctl restart meshdesk-relay 2>&1; sleep 1; systemctl is-active meshdesk-relay 2>&1 || true`, nil
	case "stop":
		return `sudo -n systemctl stop meshdesk-relay 2>&1 || systemctl stop meshdesk-relay 2>&1; systemctl is-active meshdesk-relay 2>&1 || true`, nil
	case "deploy":
		proxy := strings.TrimRight(t.GhProxy, "/") + "/"
		if t.GhProxy == "" {
			proxy = "https://gh-proxy.org/"
		}
		scriptURL := proxy + "https://github.com/fjl-gj/meshdesk/releases/latest/download/install-relay-ubuntu.sh"
		envParts := []string{
			"GH_PROXY=" + shellSingleQuote(proxy),
			"FORCE_UPDATE=1",
		}
		if t.Secret != "" {
			envParts = append(envParts, "RELAY_SECRET="+shellSingleQuote(t.Secret))
		}
		port := t.RelayPort
		if _, err := strconv.Atoi(port); err != nil || port == "" {
			port = "9443"
		}
		return fmt.Sprintf(
			`set -e; curl -fSL %s -o /tmp/install-relay-ubuntu.sh; %s bash /tmp/install-relay-ubuntu.sh %s`,
			shellSingleQuote(scriptURL),
			strings.Join(envParts, " "),
			port,
		), nil
	default:
		return "", fmt.Errorf("不支持的运维动作: %s", action)
	}
}

var sshKnownHostsMu sync.Mutex

func tofuHostKeyCallback() ssh.HostKeyCallback {
	return func(hostname string, _ net.Addr, key ssh.PublicKey) error {
		hostKey := strings.ToLower(strings.TrimSpace(hostname))
		fp := ssh.FingerprintSHA256(key)
		home, _ := os.UserHomeDir()
		if home == "" {
			return nil
		}
		storeDir := filepath.Join(home, ".meshdesk")
		storePath := filepath.Join(storeDir, "ssh_known_hosts.json")

		sshKnownHostsMu.Lock()
		defer sshKnownHostsMu.Unlock()
		known := map[string]string{}
		if raw, err := os.ReadFile(storePath); err == nil {
			_ = json.Unmarshal(raw, &known)
		}
		if existing, ok := known[hostKey]; ok {
			if existing == fp {
				return nil
			}
			return fmt.Errorf(
				"SSH 主机指纹变更（疑似中间人攻击或重装了服务器）：%s 期望 %s，实际 %s；若确认是自己重装了 VPS，请删除 %s 中对应记录后重试",
				hostKey, existing, fp, storePath,
			)
		}
		known[hostKey] = fp
		_ = os.MkdirAll(storeDir, 0o700)
		if b, err := json.MarshalIndent(known, "", "  "); err == nil {
			_ = os.WriteFile(storePath, b, 0o600)
		}
		return nil
	}
}

func runRemoteSSH(addr, user string, auths []ssh.AuthMethod, command string, timeout time.Duration) (string, error) {
	cfg := &ssh.ClientConfig{
		User:            user,
		Auth:            auths,
		HostKeyCallback: tofuHostKeyCallback(),
		Timeout:         12 * time.Second,
	}
	client, err := ssh.Dial("tcp", addr, cfg)
	if err != nil {
		return "", err
	}
	defer client.Close()

	sess, err := client.NewSession()
	if err != nil {
		return "", err
	}
	defer sess.Close()

	var out bytes.Buffer
	sess.Stdout = &out
	sess.Stderr = &out

	done := make(chan error, 1)
	go func() { done <- sess.Run(command) }()
	select {
	case err = <-done:
		return strings.TrimSpace(out.String()), err
	case <-time.After(timeout):
		_ = sess.Close()
		return strings.TrimSpace(out.String()), fmt.Errorf("SSH 执行超时 (%s)", timeout)
	}
}

func loadSSHKeySigner(privPath string) (ssh.Signer, error) {
	raw, err := os.ReadFile(privPath)
	if err != nil {
		return nil, fmt.Errorf("无法读取私钥 %s：%w", privPath, err)
	}
	signer, err := ssh.ParsePrivateKey(raw)
	if err != nil {
		return nil, fmt.Errorf("解析私钥失败（不支持带口令加密的私钥，请使用无口令专钥）：%w", err)
	}
	return signer, nil
}

func (s *Server) handleLocalRelaySSHPubKey(w http.ResponseWriter, r *http.Request) {
	keyPath := strings.TrimSpace(r.URL.Query().Get("keyPath"))
	pubLine, fp, priv, pub, ok := readLocalSSHPubKey(keyPath)
	writePlainJSON(w, http.StatusOK, map[string]any{
		"exists":      ok,
		"privateKey":  priv,
		"publicKey":   pub,
		"fingerprint": fp,
		"pubLine":     pubLine,
	})
}

func (s *Server) handleLocalRelaySSHKeygen(w http.ResponseWriter, r *http.Request) {
	var body struct {
		KeyPath string `json:"keyPath"`
	}
	_ = json.NewDecoder(r.Body).Decode(&body)
	pubLine, fp, priv, pub, err := generateLocalEd25519Key(body.KeyPath)
	if err != nil {
		writePlainJSON(w, http.StatusInternalServerError, map[string]any{"ok": false, "error": err.Error()})
		return
	}
	writePlainJSON(w, http.StatusOK, map[string]any{
		"ok":          true,
		"exists":      true,
		"privateKey":  priv,
		"publicKey":   pub,
		"fingerprint": fp,
		"pubLine":     pubLine,
	})
}

func (s *Server) handleLocalRelaySSHSetupKey(w http.ResponseWriter, r *http.Request) {
	var body struct {
		ID       string `json:"id"`
		SSHHost  string `json:"sshHost"`
		SSHPort  int    `json:"sshPort"`
		SSHUser  string `json:"sshUser"`
		KeyPath  string `json:"sshKeyPath"`
		Password string `json:"password"`
	}
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
		writePlainJSON(w, http.StatusBadRequest, map[string]any{"ok": false, "error": "invalid json"})
		return
	}
	if strings.TrimSpace(body.Password) == "" {
		writePlainJSON(w, http.StatusBadRequest, map[string]any{"ok": false, "error": "请输入一次性 SSH 登录密码（仅本次安装公钥，不保存）"})
		return
	}
	var prof store.RelayProfile
	if body.ID != "" && s.relayStore != nil {
		prof, _ = s.relayStore.Get(body.ID)
	}
	target, err := resolveRelaySSHTarget(prof, body.SSHHost, body.SSHUser, body.KeyPath, body.SSHPort)
	if err != nil {
		writePlainJSON(w, http.StatusBadRequest, map[string]any{"ok": false, "error": err.Error()})
		return
	}
	pubLine, fp, privPath, _, ok := readLocalSSHPubKey(target.KeyPath)
	if !ok {
		pubLine, fp, privPath, _, err = generateLocalEd25519Key(target.KeyPath)
		if err != nil {
			writePlainJSON(w, http.StatusInternalServerError, map[string]any{"ok": false, "error": "自动生成本地密钥失败: " + err.Error()})
			return
		}
	}
	addr := net.JoinHostPort(target.Host, strconv.Itoa(target.Port))
	installCmd := fmt.Sprintf(
		`set -e; mkdir -p ~/.ssh && chmod 700 ~/.ssh && touch ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys; KEY=%s; grep -qxF "$KEY" ~/.ssh/authorized_keys || printf '%%s\n' "$KEY" >> ~/.ssh/authorized_keys; echo "PUBKEY_INSTALLED"`,
		shellSingleQuote(pubLine),
	)
	auths := []ssh.AuthMethod{
		ssh.Password(body.Password),
		ssh.KeyboardInteractive(func(_, _ string, qs []string, _ []bool) ([]string, error) {
			ans := make([]string, len(qs))
			for i := range qs {
				ans[i] = body.Password
			}
			return ans, nil
		}),
	}
	out, err := runRemoteSSH(addr, target.User, auths, installCmd, 20*time.Second)
	if err != nil {
		writePlainJSON(w, http.StatusBadGateway, map[string]any{
			"ok":     false,
			"error":  "密码登录或写入公钥失败: " + err.Error(),
			"output": out,
		})
		return
	}
	// Verify passwordless login immediately using the private key.
	signer, err := loadSSHKeySigner(privPath)
	if err != nil {
		writePlainJSON(w, http.StatusOK, map[string]any{
			"ok":          true,
			"verified":    false,
			"fingerprint": fp,
			"output":      "公钥已写入服务器，但本地私钥校验失败: " + err.Error(),
		})
		return
	}
	verifyOut, verr := runRemoteSSH(addr, target.User, []ssh.AuthMethod{ssh.PublicKeys(signer)}, `echo "免密验证通过: $(whoami)@$(hostname)"`, 15*time.Second)
	if verr != nil {
		writePlainJSON(w, http.StatusOK, map[string]any{
			"ok":          true,
			"verified":    false,
			"fingerprint": fp,
			"output":      "公钥已写入 ~/.ssh/authorized_keys，但免密复测失败（请检查服务器 sshd_config 是否启用 PubkeyAuthentication）: " + verr.Error(),
		})
		return
	}
	writePlainJSON(w, http.StatusOK, map[string]any{
		"ok":          true,
		"verified":    true,
		"fingerprint": fp,
		"privateKey":  privPath,
		"output":      verifyOut,
	})
}

func (s *Server) handleLocalRelaySSHExec(w http.ResponseWriter, r *http.Request) {
	var body struct {
		ID      string `json:"id"`
		Action  string `json:"action"`
		SSHHost string `json:"sshHost"`
		SSHPort int    `json:"sshPort"`
		SSHUser string `json:"sshUser"`
		KeyPath string `json:"sshKeyPath"`
	}
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
		writePlainJSON(w, http.StatusBadRequest, map[string]any{"ok": false, "error": "invalid json"})
		return
	}
	var prof store.RelayProfile
	if body.ID != "" && s.relayStore != nil {
		prof, _ = s.relayStore.Get(body.ID)
	}
	target, err := resolveRelaySSHTarget(prof, body.SSHHost, body.SSHUser, body.KeyPath, body.SSHPort)
	if err != nil {
		writePlainJSON(w, http.StatusBadRequest, map[string]any{"ok": false, "error": err.Error()})
		return
	}
	cmdStr, err := buildRelaySSHCommand(body.Action, target)
	if err != nil {
		writePlainJSON(w, http.StatusBadRequest, map[string]any{"ok": false, "error": err.Error()})
		return
	}
	signer, err := loadSSHKeySigner(target.KeyPath)
	if err != nil {
		writePlainJSON(w, http.StatusBadRequest, map[string]any{"ok": false, "error": err.Error() + "（请先点击「一键生成密钥」或「配置免密」）"})
		return
	}
	timeout := 45 * time.Second
	if strings.EqualFold(strings.TrimSpace(body.Action), "deploy") {
		timeout = 180 * time.Second
	}
	addr := net.JoinHostPort(target.Host, strconv.Itoa(target.Port))
	out, runErr := runRemoteSSH(addr, target.User, []ssh.AuthMethod{ssh.PublicKeys(signer)}, cmdStr, timeout)
	if runErr != nil {
		writePlainJSON(w, http.StatusOK, map[string]any{
			"ok":     false,
			"target": target.User + "@" + addr,
			"error":  runErr.Error(),
			"output": out,
		})
		return
	}
	writePlainJSON(w, http.StatusOK, map[string]any{
		"ok":     true,
		"target": target.User + "@" + addr,
		"output": out,
	})
}
