//go:build !desktop

package main

import (
	"log"
	"net"
	"net/http"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/server"
)

func acquireSingleInstance(_ string) bool { return true }

func runBridgeHost(addr string, ln net.Listener, srv *server.Server, _ bool) {
	if ln != nil {
		log.Fatal(http.Serve(ln, srv))
		return
	}
	log.Fatal(http.ListenAndServe(addr, srv))
}
