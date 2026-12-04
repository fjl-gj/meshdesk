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

const relayVersion = "0.10.4"

func envBool(key string) bool {
	v := strings.ToLower(strings.TrimSpace(os.Getenv(key)))
	return v == "1" || v == "true" || v == "yes" || v == "on"
}

func main() {
	port := flag.Int("port", 19443, "Relay TCP listen port (any port allowed)")
	host := flag.String("host", "0.0.0.0", "Listen host")
	secretFlag := flag.String("secret", os.Getenv("MESHDESK_RELAY_SECRET"), "Shared secret for bridge registration")
	disableUpdate := flag.Bool("disable-update", envBool("RELAY_DISABLE_UPDATE"), "Disable remote /_relay/update endpoint")
	doUpdate := flag.Bool("update", false, "Download and apply latest GitHub Release")
	ghProxy := flag.String("gh-proxy", os.Getenv("GH_PROXY"), "Optional GitHub mirror prefix")
	flag.Parse()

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

	addr := fmt.Sprintf("%s:%d", *host, *port)
	hub := NewRelayHub(secret, *disableUpdate)

	fmt.Println("==============================================")
	fmt.Printf("  MeshDesk Zero-Knowledge Relay v%s\n", relayVersion)
	fmt.Println("==============================================")
	fmt.Printf("  Listen : %s\n", addr)
	fmt.Printf("  Secret : %s\n", secret)
	fmt.Printf("  Update : %v\n", !*disableUpdate)
	fmt.Println("  Mode   : Zero-Knowledge E2EE Dumb Pipe (no keys stored)")
	fmt.Println("==============================================")

	srv := &http.Server{
		Addr:              addr,
		Handler:           hub,
		ReadHeaderTimeout: 15 * time.Second,
		IdleTimeout:       120 * time.Second,
	}
	log.Fatal(srv.ListenAndServe())
}
