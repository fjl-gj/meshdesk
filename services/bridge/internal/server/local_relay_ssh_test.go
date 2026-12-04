package server

import (
	"path/filepath"
	"strings"
	"testing"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/store"
)

func TestResolveRelaySSHTargetDefaultsFromURL(t *testing.T) {
	prof := store.RelayProfile{
		URL:    "http://203.0.113.42:19443",
		Secret: "s3cr3t'quote",
	}
	target, err := resolveRelaySSHTarget(prof, "", "", "", 0)
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if target.Host != "203.0.113.42" || target.Port != 22 || target.User != "root" || target.RelayPort != "19443" {
		t.Fatalf("unexpected target: %+v", target)
	}
	cmd, err := buildRelaySSHCommand("deploy", target)
	if err != nil {
		t.Fatalf("build deploy cmd: %v", err)
	}
	if !strings.Contains(cmd, "19443") || !strings.Contains(cmd, `RELAY_SECRET='s3cr3t'\''quote'`) {
		t.Fatalf("expected safe single-quoted secret and port, got: %s", cmd)
	}
	if _, err := buildRelaySSHCommand("rm -rf /", target); err == nil {
		t.Fatalf("expected non-whitelisted action to be rejected")
	}
}

func TestGenerateAndLoadLocalEd25519Key(t *testing.T) {
	dir := t.TempDir()
	priv := filepath.Join(dir, "id_ed25519")
	pubLine, fp, rp, rpub, err := generateLocalEd25519Key(priv)
	if err != nil {
		t.Fatalf("generateLocalEd25519Key failed: %v", err)
	}
	if !strings.HasPrefix(pubLine, "ssh-ed25519 ") || !strings.HasPrefix(fp, "SHA256:") || rp != priv || rpub != priv+".pub" {
		t.Fatalf("unexpected keygen output: pub=%q fp=%q rp=%q rpub=%q", pubLine, fp, rp, rpub)
	}
	readPub, readFp, _, _, ok := readLocalSSHPubKey(priv)
	if !ok || readPub != pubLine || readFp != fp {
		t.Fatalf("readLocalSSHPubKey mismatch: ok=%v pub=%q fp=%q", ok, readPub, readFp)
	}
	if _, err := loadSSHKeySigner(priv); err != nil {
		t.Fatalf("loadSSHKeySigner failed: %v", err)
	}
}
