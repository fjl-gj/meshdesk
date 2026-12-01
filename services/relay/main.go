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
)

const relayVersion = "0.3.0-e2ee"

func main() {
	port := flag.Int("port", 19443, "Relay TCP listen port (any port allowed)")
	host := flag.String("host", "0.0.0.0", "Listen host")
	secretFlag := flag.String("secret", os.Getenv("AGY_RELAY_SECRET"), "Shared secret for bridge registration")
	flag.Parse()

	secret := strings.TrimSpace(*secretFlag)
	if secret == "" {
		buf := make([]byte, 16)
		_, _ = rand.Read(buf)
		secret = hex.EncodeToString(buf)
	}

	addr := fmt.Sprintf("%s:%d", *host, *port)
	hub := NewRelayHub(secret)

	fmt.Println("==============================================")
	fmt.Printf("  Antigravity Zero-Knowledge Relay v%s\n", relayVersion)
	fmt.Println("==============================================")
	fmt.Printf("  Listen : %s\n", addr)
	fmt.Printf("  Secret : %s\n", secret)
	fmt.Println("  Mode   : Zero-Knowledge E2EE Dumb Pipe (no keys stored)")
	fmt.Println("==============================================")

	log.Fatal(http.ListenAndServe(addr, hub))
}
