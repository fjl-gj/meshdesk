package relayclient

import (
	"bufio"
	"bytes"
	"io"
	"net"
	"testing"
)

func TestBufferedConnPreservesPreReadYamuxBytes(t *testing.T) {
	c1, c2 := net.Pipe()
	defer c1.Close()
	defer c2.Close()

	go func() {
		_, _ = c2.Write([]byte("HTTP/1.1 101 Switching Protocols\r\n\r\nYAMUX_FIRST_FRAME"))
		_ = c2.Close()
	}()

	br := bufio.NewReader(c1)
	headerLine, err := br.ReadString('\n')
	if err != nil || len(headerLine) == 0 {
		t.Fatalf("read status line: %v", err)
	}
	_, _ = br.ReadString('\n') // blank line

	bc := &bufferedConn{Conn: c1, r: br}
	rest, err := io.ReadAll(bc)
	if err != nil {
		t.Fatalf("read bufferedConn: %v", err)
	}
	if !bytes.Equal(rest, []byte("YAMUX_FIRST_FRAME")) {
		t.Fatalf("expected YAMUX_FIRST_FRAME, got %q", string(rest))
	}
}
