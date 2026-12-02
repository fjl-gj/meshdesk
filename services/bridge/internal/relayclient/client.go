package relayclient

import (
	"bufio"
	"crypto/tls"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/url"
	"strings"
	"time"

	"github.com/hashicorp/yamux"
)

// RunForever connects outbound to the relay server and serves handler over yamux.
func RunForever(relayURL, secret, nodeID string, handler http.Handler) {
	backoff := 2 * time.Second
	for {
		err := connectAndServe(relayURL, secret, nodeID, handler)
		if err != nil {
			log.Printf("[relay] disconnected (%v), reconnecting in %s...", err, backoff)
		} else {
			log.Printf("[relay] tunnel closed, reconnecting in %s...", backoff)
		}
		time.Sleep(backoff)
		if backoff < 15*time.Second {
			backoff *= 2
		}
	}
}

func connectAndServe(relayURL, secret, nodeID string, handler http.Handler) error {
	u, err := url.Parse(strings.TrimSpace(relayURL))
	if err != nil || u.Host == "" {
		return fmt.Errorf("invalid relay url: %s", relayURL)
	}
	addr := u.Host
	if !strings.Contains(addr, ":") {
		if u.Scheme == "https" {
			addr += ":443"
		} else {
			addr += ":80"
		}
	}

	var conn net.Conn
	if u.Scheme == "https" {
		conn, err = tls.DialWithDialer(&net.Dialer{Timeout: 10 * time.Second}, "tcp", addr, &tls.Config{
			ServerName: u.Hostname(),
		})
	} else {
		conn, err = net.DialTimeout("tcp", addr, 10*time.Second)
	}
	if err != nil {
		return err
	}
	defer conn.Close()

	reqStr := fmt.Sprintf(
		"POST /_bridge/connect?node=%s HTTP/1.1\r\nHost: %s\r\nUpgrade: meshdesk-relay\r\nConnection: Upgrade\r\nX-Relay-Secret: %s\r\n\r\n",
		url.QueryEscape(nodeID),
		u.Host,
		secret,
	)
	if _, err := io.WriteString(conn, reqStr); err != nil {
		return err
	}

	br := bufio.NewReader(conn)
	resp, err := http.ReadResponse(br, &http.Request{Method: http.MethodPost})
	if err != nil {
		return err
	}
	if resp.StatusCode != http.StatusSwitchingProtocols {
		return fmt.Errorf("relay rejected handshake: HTTP %d", resp.StatusCode)
	}

	cfg := yamux.DefaultConfig()
	cfg.KeepAliveInterval = 15 * time.Second
	cfg.ConnectionWriteTimeout = 20 * time.Second
	cfg.LogOutput = io.Discard

	sess, err := yamux.Server(conn, cfg)
	if err != nil {
		return err
	}
	defer sess.Close()

	log.Printf("[relay] connected to %s as node '%s'", u.Host, nodeID)
	srv := &http.Server{Handler: handler}
	return srv.Serve(sess)
}
