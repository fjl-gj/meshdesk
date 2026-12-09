package main

import (
	"crypto/rand"
	"encoding/hex"
	"flag"
	"fmt"
	"log"
	"net/http"
	"os"
	"strings"
	"time"
)

const relayVersion = "0.10.9"

func envBool(key string) bool {
	v := strings.ToLower(strings.TrimSpace(os.Getenv(key)))
	return v == "1" || v == "true" || v == "yes" || v == "on"
}

func main() {
	port := flag.Int("port", 19443, "Relay TCP listen port (any port allowed)")
	host := flag.String("host", "0.0.0.0", "Listen host")
	secretFlag := flag.String("secret", os.Getenv("MESHDESK_RELAY_SECRET"), "Shared secret for bridge registration")
	tokenKeyFlag := flag.String("token-key", os.Getenv("MESHDESK_TOKEN_KEY"), "HMAC signing key for managed mdk1.* tokens")
	revokedFileFlag := flag.String("revoked-file", os.Getenv("MESHDESK_REVOKED_FILE"), "Optional hot-reloaded revoked UID list file")
	issueToken := flag.Bool("issue-token", false, "Mint a signed managed relay token (mdk1.*) and exit")
	issueUID := flag.String("uid", "", "User ID for -issue-token")
	issuePlan := flag.String("plan", "pro", "Plan tier for -issue-token (trial/pro/team)")
	issueDays := flag.Int("days", 30, "Validity duration in days for -issue-token")
	issueMaxNodes := flag.Int("max-nodes", 3, "Max concurrent online hosts for -issue-token")
	disableUpdate := flag.Bool("disable-update", envBool("RELAY_DISABLE_UPDATE"), "Disable remote /_relay/update endpoint")
	doUpdate := flag.Bool("update", false, "Download and apply latest GitHub Release")
	ghProxy := flag.String("gh-proxy", os.Getenv("GH_PROXY"), "Optional GitHub mirror prefix")
	flag.Parse()

	if *issueToken {
		days := *issueDays
		if days <= 0 {
			days = 30
		}
		tok, err := IssueRelayToken(*tokenKeyFlag, TokenClaims{
			UID:      *issueUID,
			Plan:     strings.TrimSpace(*issuePlan),
			Exp:      time.Now().Add(time.Duration(days) * 24 * time.Hour).Unix(),
			MaxNodes: *issueMaxNodes,
		})
		if err != nil {
			log.Fatalf("issue token failed: %v", err)
		}
		fmt.Println(tok)
		return
	}

	if *doUpdate {
		if err := selfUpdateRelay(*ghProxy); err != nil {
			log.Fatalf("update failed: %v", err)
		}
		return
	}

	secret := strings.TrimSpace(*secretFlag)
	if secret == "" {
		buf := make([]byte, 16)
		_, _ = rand.Read(buf)
		secret = hex.EncodeToString(buf)
	}
	tokenKey := strings.TrimSpace(*tokenKeyFlag)

	addr := fmt.Sprintf("%s:%d", *host, *port)
	hub := NewRelayHubWithTokenKey(secret, tokenKey, *disableUpdate)
	revokedFile := strings.TrimSpace(*revokedFileFlag)
	if revokedFile == "" && tokenKey != "" {
		revokedFile = "/etc/meshdesk-relay.revoked"
	}
	hub.SetRevocationFile(revokedFile)

	fmt.Println("==============================================")
	fmt.Printf("  MeshDesk Zero-Knowledge Relay v%s\n", relayVersion)
	fmt.Println("==============================================")
	fmt.Printf("  Listen : %s\n", addr)
	fmt.Printf("  Secret : %s\n", secret)
	fmt.Printf("  Cloud  : %v\n", tokenKey != "")
	fmt.Printf("  Update : %v\n", !*disableUpdate)
	fmt.Println("  Mode   : Zero-Knowledge E2EE Dumb Pipe (no keys stored)")
	fmt.Println("==============================================")

	srv := &http.Server{
		Addr:              addr,
		Handler:           hub,
		ReadHeaderTimeout: 15 * time.Second,
		IdleTimeout:       120 * time.Second,
		MaxHeaderBytes:    64 << 10,
	}
	log.Fatal(srv.ListenAndServe())
}
