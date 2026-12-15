package server

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/store"
)

const defaultAccountAPIBase = "https://account.meshdeskai.com"

type localAccountSession struct {
	APIBase      string `json:"apiBase"`
	SessionToken string `json:"sessionToken"`
	Email        string `json:"email,omitempty"`
}

func (s *Server) accountSessionPath() string {
	s.mu.RLock()
	cfgPath := s.launchCfgPath
	s.mu.RUnlock()
	if cfgPath != "" {
		return filepath.Join(filepath.Dir(cfgPath), "account.json")
	}
	home, _ := os.UserHomeDir()
	return filepath.Join(home, ".meshdesk", "account.json")
}

func (s *Server) loadAccountSession() localAccountSession {
	sess := localAccountSession{APIBase: defaultAccountAPIBase}
	if envBase := strings.TrimRight(strings.TrimSpace(os.Getenv("MESHDESK_ACCOUNT_URL")), "/"); envBase != "" {
		sess.APIBase = envBase
	}
	raw, err := os.ReadFile(s.accountSessionPath())
	if err != nil {
		return sess
	}
	var saved localAccountSession
	if json.Unmarshal(raw, &saved) == nil {
		if strings.TrimSpace(saved.APIBase) != "" {
			sess.APIBase = strings.TrimRight(strings.TrimSpace(saved.APIBase), "/")
		}
		sess.SessionToken = strings.TrimSpace(saved.SessionToken)
		sess.Email = strings.TrimSpace(saved.Email)
	}
	return sess
}

func (s *Server) saveAccountSession(sess localAccountSession) error {
	p := s.accountSessionPath()
	_ = os.MkdirAll(filepath.Dir(p), 0o700)
	if strings.TrimSpace(sess.APIBase) == "" {
		sess.APIBase = defaultAccountAPIBase
	}
	raw, err := json.MarshalIndent(sess, "", "  ")
	if err != nil {
		return err
	}
	return os.WriteFile(p, raw, 0o600)
}

func (s *Server) clearAccountSession() {
	_ = os.Remove(s.accountSessionPath())
}

func desktopDeviceLabel() string {
	host, _ := os.Hostname()
	host = strings.TrimSpace(host)
	if host == "" {
		return "MeshDesk Desktop (" + runtime.GOOS + ")"
	}
	return fmt.Sprintf("MeshDesk Desktop · %s (%s)", host, runtime.GOOS)
}

func callAccountAPI(base, path, method, bearer string, body any) (int, map[string]any, error) {
	var rdr io.Reader
	if body != nil {
		b, err := json.Marshal(body)
		if err != nil {
			return 0, nil, err
		}
		rdr = bytes.NewReader(b)
	}
	req, err := http.NewRequest(method, strings.TrimRight(base, "/")+"/account-api"+path, rdr)
	if err != nil {
		return 0, nil, err
	}
	req.Header.Set("Accept", "application/json")
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	if strings.TrimSpace(bearer) != "" {
		req.Header.Set("Authorization", "Bearer "+strings.TrimSpace(bearer))
	}
	resp, err := (&http.Client{Timeout: 12 * time.Second}).Do(req)
	if err != nil {
		return 0, nil, err
	}
	defer resp.Body.Close()
	out := map[string]any{}
	_ = json.NewDecoder(io.LimitReader(resp.Body, 256<<10)).Decode(&out)
	return resp.StatusCode, out, nil
}

func (s *Server) handleLocalAccountRoute(w http.ResponseWriter, r *http.Request) {
	sub := strings.TrimPrefix(r.URL.Path, "/local/account")
	switch {
	case sub == "/state" && r.Method == http.MethodGet:
		s.handleLocalAccountState(w)
	case sub == "/request-code" && r.Method == http.MethodPost:
		s.handleLocalAccountRequestCode(w, r)
	case (sub == "/login" || sub == "/register" || sub == "/reset-password") && r.Method == http.MethodPost:
		s.handleLocalAccountAuth(w, r, sub)
	case sub == "/redeem" && r.Method == http.MethodPost:
		s.handleLocalAccountRedeem(w, r)
	case sub == "/apply-relay" && r.Method == http.MethodPost:
		s.handleLocalAccountApplyRelay(w, r)
	case sub == "/logout" && r.Method == http.MethodPost:
		s.handleLocalAccountLogout(w)
	default:
		http.NotFound(w, r)
	}
}

func (s *Server) handleLocalAccountState(w http.ResponseWriter) {
	sess := s.loadAccountSession()
	res := map[string]any{"loggedIn": false, "apiBase": sess.APIBase, "relayUrl": "https://relay.meshdeskai.com", "tokens": []any{}}
	if stCode, stBody, err := callAccountAPI(sess.APIBase, "/status", http.MethodGet, "", nil); err == nil && stCode == http.StatusOK {
		if ru, ok := stBody["relayUrl"].(string); ok && ru != "" {
			res["relayUrl"] = ru
		}
		res["smtpConfigured"] = stBody["smtpConfigured"]
	}
	if sess.SessionToken == "" {
		writePlainJSON(w, http.StatusOK, res)
		return
	}
	code, me, err := callAccountAPI(sess.APIBase, "/auth/me", http.MethodGet, sess.SessionToken, nil)
	if err != nil {
		res["error"] = "连接账号服务器失败"
		writePlainJSON(w, http.StatusOK, res)
		return
	}
	if code == http.StatusUnauthorized || me["authenticated"] != true {
		s.clearAccountSession()
		writePlainJSON(w, http.StatusOK, res)
		return
	}
	res["loggedIn"] = true
	res["user"] = me["user"]
	res["vaultVersion"] = me["vaultVersion"]
	if tCode, tBody, tErr := callAccountAPI(sess.APIBase, "/tokens", http.MethodGet, sess.SessionToken, nil); tErr == nil && tCode == http.StatusOK {
		if toks, ok := tBody["tokens"]; ok {
			res["tokens"] = toks
		}
		if ru, ok := tBody["relayUrl"].(string); ok && ru != "" {
			res["relayUrl"] = ru
		}
		ruStr, _ := res["relayUrl"].(string)
		if s.syncExistingOfficialRelay(ruStr, res["tokens"]) {
			res["relayAutoSynced"] = true
		}
	}
	writePlainJSON(w, http.StatusOK, res)
}

// syncExistingOfficialRelay silently upgrades an already-configured local mdk1.* official relay
// entry in-place when the cloud account has a newer merged/renewed active token, without ever
// touching or switching away from a user's private self-hosted relay.
func (s *Server) syncExistingOfficialRelay(relayURL string, rawTokens any) bool {
	relayURL = strings.TrimRight(strings.TrimSpace(relayURL), "/")
	if relayURL == "" {
		relayURL = "https://relay.meshdeskai.com"
	}
	tok := firstActiveManagedToken(rawTokens)
	if tok == "" {
		return false
	}
	s.mu.RLock()
	rs := s.relayStore
	s.mu.RUnlock()
	if rs == nil {
		return false
	}
	activeID, existing := rs.List()
	for _, it := range existing {
		isOfficial := strings.EqualFold(strings.TrimRight(it.URL, "/"), relayURL) || strings.HasPrefix(it.Secret, "mdk1.")
		if !isOfficial {
			continue
		}
		if strings.TrimRight(it.URL, "/") == relayURL && it.Secret == tok {
			return false
		}
		updated := it
		updated.URL = relayURL
		updated.Secret = tok
		if saved, err := rs.Upsert(updated); err == nil {
			if activeID == saved.ID {
				s.applyRelayTarget(relayURL, tok, saved.NodeID)
			}
			return true
		}
		return false
	}
	return false
}

func firstActiveManagedToken(rawTokens any) string {
	list, ok := rawTokens.([]any)
	if !ok {
		return ""
	}
	for _, item := range list {
		m, _ := item.(map[string]any)
		st, _ := m["status"].(string)
		cand, _ := m["token"].(string)
		if st == "active" && strings.HasPrefix(cand, "mdk1.") {
			return cand
		}
	}
	return ""
}

func (s *Server) handleLocalAccountRequestCode(w http.ResponseWriter, r *http.Request) {
	var body map[string]any
	if json.NewDecoder(r.Body).Decode(&body) != nil {
		writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": "请求格式无效"})
		return
	}
	sess := s.loadAccountSession()
	code, out, err := callAccountAPI(sess.APIBase, "/auth/request-code", http.MethodPost, "", body)
	if err != nil {
		writePlainJSON(w, http.StatusBadGateway, map[string]string{"error": "无法连接账号服务: " + err.Error()})
		return
	}
	writePlainJSON(w, code, out)
}

func (s *Server) handleLocalAccountAuth(w http.ResponseWriter, r *http.Request, action string) {
	var body map[string]any
	if json.NewDecoder(r.Body).Decode(&body) != nil {
		writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": "请求格式无效"})
		return
	}
	body["clientType"] = "desktop"
	body["deviceLabel"] = desktopDeviceLabel()
	sess := s.loadAccountSession()
	code, out, err := callAccountAPI(sess.APIBase, "/auth"+action, http.MethodPost, "", body)
	if err != nil {
		writePlainJSON(w, http.StatusBadGateway, map[string]string{"error": "无法连接账号服务: " + err.Error()})
		return
	}
	if code != http.StatusOK {
		writePlainJSON(w, code, out)
		return
	}
	tok, _ := out["sessionToken"].(string)
	if strings.TrimSpace(tok) == "" {
		writePlainJSON(w, http.StatusBadGateway, map[string]string{"error": "账号服务未返回会话令牌"})
		return
	}
	email := ""
	if u, ok := out["user"].(map[string]any); ok {
		email, _ = u["email"].(string)
	}
	_ = s.saveAccountSession(localAccountSession{APIBase: sess.APIBase, SessionToken: tok, Email: email})
	delete(out, "sessionToken")
	writePlainJSON(w, http.StatusOK, out)
}

func (s *Server) handleLocalAccountRedeem(w http.ResponseWriter, r *http.Request) {
	sess := s.loadAccountSession()
	if sess.SessionToken == "" {
		writePlainJSON(w, http.StatusUnauthorized, map[string]string{"error": "请先登录 MeshDesk 账号"})
		return
	}
	var body map[string]any
	if json.NewDecoder(r.Body).Decode(&body) != nil {
		writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": "请求格式无效"})
		return
	}
	code, out, err := callAccountAPI(sess.APIBase, "/tokens/redeem", http.MethodPost, sess.SessionToken, body)
	if err != nil {
		writePlainJSON(w, http.StatusBadGateway, map[string]string{"error": "兑换请求失败: " + err.Error()})
		return
	}
	writePlainJSON(w, code, out)
}

func (s *Server) handleLocalAccountApplyRelay(w http.ResponseWriter, r *http.Request) {
	var body struct {
		RelayURL string `json:"relayUrl"`
		Token    string `json:"token"`
	}
	_ = json.NewDecoder(r.Body).Decode(&body)
	relayURL := strings.TrimRight(strings.TrimSpace(body.RelayURL), "/")
	tok := strings.TrimSpace(body.Token)
	if tok == "" {
		sess := s.loadAccountSession()
		if sess.SessionToken == "" {
			writePlainJSON(w, http.StatusUnauthorized, map[string]string{"error": "请先登录账号"})
			return
		}
		tCode, tBody, err := callAccountAPI(sess.APIBase, "/tokens", http.MethodGet, sess.SessionToken, nil)
		if err != nil || tCode != http.StatusOK {
			writePlainJSON(w, http.StatusBadGateway, map[string]string{"error": "拉取账号中继凭证失败"})
			return
		}
		if relayURL == "" {
			relayURL, _ = tBody["relayUrl"].(string)
		}
		if list, ok := tBody["tokens"].([]any); ok {
			for _, item := range list {
				m, _ := item.(map[string]any)
				st, _ := m["status"].(string)
				cand, _ := m["token"].(string)
				if st == "active" && strings.HasPrefix(cand, "mdk1.") {
					tok = cand
					break
				}
			}
		}
	}
	if relayURL == "" {
		relayURL = "https://relay.meshdeskai.com"
	}
	if !strings.HasPrefix(tok, "mdk1.") {
		writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": "当前账号暂无有效官方中继凭证，请先兑换体验码或升级订阅"})
		return
	}
	s.mu.RLock()
	rs, nodeID := s.relayStore, s.nodeID
	s.mu.RUnlock()
	if rs != nil {
		prof := store.RelayProfile{Name: "MeshDesk Cloud 官方节点", URL: relayURL, Secret: tok, NodeID: nodeID}
		_, existing := rs.List()
		for _, it := range existing {
			if strings.EqualFold(strings.TrimRight(it.URL, "/"), relayURL) || strings.HasPrefix(it.Secret, "mdk1.") {
				prof.ID = it.ID
				if it.Name != "" {
					prof.Name = it.Name
				}
				if it.NodeID != "" {
					prof.NodeID = it.NodeID
				}
				break
			}
		}
		if saved, err := rs.Upsert(prof); err == nil {
			_, _, _ = rs.SetActive(saved.ID)
			nodeID = saved.NodeID
		}
	}
	s.applyRelayTarget(relayURL, tok, nodeID)
	writePlainJSON(w, http.StatusOK, map[string]any{"ok": true, "relayUrl": relayURL})
}

func (s *Server) handleLocalAccountLogout(w http.ResponseWriter) {
	sess := s.loadAccountSession()
	if sess.SessionToken != "" {
		_, _, _ = callAccountAPI(sess.APIBase, "/auth/logout", http.MethodPost, sess.SessionToken, map[string]any{})
	}
	s.clearAccountSession()
	writePlainJSON(w, http.StatusOK, map[string]any{"ok": true})
}
