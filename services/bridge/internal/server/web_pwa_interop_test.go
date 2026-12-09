package server

import (
	"fmt"
	"net/http/httptest"
	"net/url"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/provider"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/security"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/store"
)

func TestWebPWAInterop(t *testing.T) {
	if _, err := exec.LookPath("node"); err != nil {
		t.Skip("node not installed")
	}
	tmp := t.TempDir()
	auth, err := security.NewAuthManager(filepath.Join(tmp, "auth"))
	if err != nil {
		t.Fatalf("auth init: %v", err)
	}
	st, err := store.NewSessionStore(filepath.Join(tmp, "sessions.json"))
	if err != nil {
		t.Fatalf("store init: %v", err)
	}
	reg := provider.NewRegistry(provider.NewCodexProvider())
	srv := New("TestDesktop", []string{tmp}, "0.12.23-test", auth, reg, st)
	ch, unsub := srv.bus().subscribe()
	defer unsub()
	ts := httptest.NewServer(srv)
	defer ts.Close()

	u, _ := url.Parse(ts.URL)
	pairCode, _ := auth.IssuePairCode(time.Minute)
	pairURI := fmt.Sprintf("meshdesk-pair://%s?code=%s&name=TestDesktop&pub=%s&tls=0",
		u.Host, url.QueryEscape(pairCode), url.QueryEscape(auth.PublicKeyB64()))

	apiPath, err := filepath.Abs(filepath.Join("..", "..", "..", "..", "apps", "web", "js", "api.js"))
	if err != nil {
		t.Fatalf("abs api.js: %v", err)
	}
	apiURL := (&url.URL{Scheme: "file", Path: "/" + filepath.ToSlash(apiPath)}).String()
	cryptoPath, err := filepath.Abs(filepath.Join("..", "..", "..", "..", "apps", "web", "js", "crypto.js"))
	if err != nil {
		t.Fatalf("abs crypto.js: %v", err)
	}
	cryptoURL := (&url.URL{Scheme: "file", Path: "/" + filepath.ToSlash(cryptoPath)}).String()

	script := fmt.Sprintf(`
const mem = new Map();
globalThis.localStorage = { getItem: k => mem.get(k) ?? null, setItem: (k,v) => mem.set(k, String(v)), removeItem: k => mem.delete(k), clear: () => mem.clear() };
const { pairHost, BridgeApi } = await import(%q);
const { encryptVault, decryptVault } = await import(%q);
const host = await pairHost(%q, 'QA-PC');
const health = await BridgeApi.health(host);
if (!health.ok && !health.status && !health.version) throw new Error('bad health: ' + JSON.stringify(health));
const provs = await BridgeApi.providers(host);
if (!Array.isArray(provs.providers)) throw new Error('bad providers');
const sess = await BridgeApi.sessions(host);
if (!Array.isArray(sess.sessions)) throw new Error('bad sessions');
const evts = [];
await BridgeApi.terminalExec(host, '', 'echo MESHDESK_WEB_E2EE_OK', 'tr_test', e => evts.push(e));
const out = evts.filter(e => e.type === 'stdout').map(e => e.text).join('');
if (!out.includes('MESHDESK_WEB_E2EE_OK')) throw new Error('bad term: ' + JSON.stringify(evts));

const vaultEnv = await encryptVault('StrongVaultPass!9', { hosts: [host] }, 'u_demo1', 1);
const dec = await decryptVault('StrongVaultPass!9', { ...vaultEnv, version: 1 }, 'u_demo1');
if (!dec.hosts || dec.hosts[0].id !== host.id) throw new Error('vault roundtrip mismatch');
let badPassErr = false;
try { await decryptVault('WrongPass123', { ...vaultEnv, version: 1 }, 'u_demo1'); } catch { badPassErr = true; }
if (!badPassErr) throw new Error('expected wrong passphrase failure');
let badVerErr = false;
try { await decryptVault('StrongVaultPass!9', { ...vaultEnv, version: 2 }, 'u_demo1'); } catch { badVerErr = true; }
if (!badVerErr) throw new Error('expected mismatched version AAD failure');
console.log('INTEROP_PASS', host.name, health.latencyMs, provs.providers.length);
`, apiURL, cryptoURL, pairURI)

	cmd := exec.Command("node", "--input-type=module", "-e", script)
	out, err := cmd.CombinedOutput()
	if err != nil {
		t.Fatalf("node interop failed: %v\n%s", err, string(out))
	}
	if !strings.Contains(string(out), "INTEROP_PASS") {
		t.Fatalf("unexpected output: %s", string(out))
	}
	select {
	case evt := <-ch:
		if evt.Type != "device_paired" {
			t.Fatalf("expected device_paired event, got %+v", evt)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("timed out waiting for device_paired event")
	}
}
