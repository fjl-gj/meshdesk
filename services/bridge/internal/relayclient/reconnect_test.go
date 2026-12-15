package relayclient

import (
	"bufio"
	"fmt"
	"io"
	"net"
	"net/http"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/hashicorp/yamux"
)

func TestManagerAutoReconnectAndForceReconnect(t *testing.T) {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()

	var (
		mu       sync.Mutex
		curSess  *yamux.Session
		curConn  net.Conn
		connCnt  atomic.Int32
		connected = make(chan int32, 8)
	)

	go func() {
		for {
			c, err := ln.Accept()
			if err != nil {
				return
			}
			go func(conn net.Conn) {
				br := bufio.NewReader(conn)
				req, err := http.ReadRequest(br)
				if err != nil {
					_ = conn.Close()
					return
				}
				_ = req.Body.Close()
				_, _ = io.WriteString(conn, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: meshdesk-relay\r\nConnection: Upgrade\r\n\r\n")
				cfg := yamux.DefaultConfig()
				cfg.LogOutput = io.Discard
				sess, err := yamux.Client(conn, cfg)
				if err != nil {
					_ = conn.Close()
					return
				}
				mu.Lock()
				if curSess != nil {
					_ = curSess.Close()
				}
				curSess = sess
				curConn = conn
				mu.Unlock()
				n := connCnt.Add(1)
				select {
				case connected <- n:
				default:
				}
			}(c)
		}
	}()

	mgr := NewManager(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.WriteString(w, "PONG:"+r.URL.Path)
	}))
	mgr.Apply("http://"+ln.Addr().String(), "test-secret", "node-1")
	defer mgr.Apply("", "", "")

	waitConn := func(want int32) {
		t.Helper()
		deadline := time.After(5 * time.Second)
		for {
			select {
			case got := <-connected:
				if got >= want {
					return
				}
			case <-deadline:
				t.Fatalf("timed out waiting for relay connection #%d (got %d)", want, connCnt.Load())
			}
		}
	}

	probeTunnel := func(path string) string {
		t.Helper()
		mu.Lock()
		sess := curSess
		mu.Unlock()
		if sess == nil {
			t.Fatal("nil yamux session")
		}
		stream, err := sess.Open()
		if err != nil {
			t.Fatalf("open stream: %v", err)
		}
		defer stream.Close()
		_, _ = fmt.Fprintf(stream, "GET %s HTTP/1.1\r\nHost: local\r\nConnection: close\r\n\r\n", path)
		resp, err := http.ReadResponse(bufio.NewReader(stream), nil)
		if err != nil {
			t.Fatalf("read tunnel resp: %v", err)
		}
		defer resp.Body.Close()
		b, _ := io.ReadAll(resp.Body)
		return string(b)
	}

	waitConn(1)
	if got := probeTunnel("/ok1"); got != "PONG:/ok1" {
		t.Fatalf("unexpected tunnel response: %q", got)
	}

	// Simulate abrupt network drop on relay side -> manager must reconnect automatically.
	mu.Lock()
	_ = curConn.Close()
	mu.Unlock()
	waitConn(2)
	if got := probeTunnel("/ok2"); got != "PONG:/ok2" {
		t.Fatalf("unexpected response after drop reconnect: %q", got)
	}

	// Simulate sleep/wake ForceReconnect -> manager must reconnect immediately.
	mgr.ForceReconnect("test-wake")
	waitConn(3)
	if got := probeTunnel("/ok3"); got != "PONG:/ok3" {
		t.Fatalf("unexpected response after ForceReconnect: %q", got)
	}
}
