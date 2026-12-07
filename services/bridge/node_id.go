package main

import (
	"crypto/sha256"
	"encoding/hex"
	"strings"
)

// deriveDefaultNodeID builds a stable, URL-safe, globally collision-resistant
// relay node ID by pairing a sanitized hostname prefix with a 64-bit SHA-256
// fingerprint derived from the bridge's persistent X25519 public key.
func deriveDefaultNodeID(hostname, pubKeyB64 string) string {
	var b strings.Builder
	prevDash := false
	for _, r := range strings.ToLower(strings.TrimSpace(hostname)) {
		isAlnum := (r >= 'a' && r <= 'z') || (r >= '0' && r <= '9')
		if isAlnum {
			b.WriteRune(r)
			prevDash = false
		} else if !prevDash && b.Len() > 0 {
			b.WriteByte('-')
			prevDash = true
		}
		if b.Len() >= 16 {
			break
		}
	}
	prefix := strings.Trim(b.String(), "-")
	if prefix == "" {
		prefix = "node"
	}

	sum := sha256.Sum256([]byte("meshdesk-node-v1:" + strings.TrimSpace(pubKeyB64)))
	fp := hex.EncodeToString(sum[:8]) // 64-bit hex fingerprint
	return prefix + "-" + fp
}
