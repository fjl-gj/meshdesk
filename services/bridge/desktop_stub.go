//go:build !desktop

package main

import (
	"log"
	"net/http"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/server"
)

func acquireSingleInstance(_ string) bool { return true }

func runBridgeHost(addr string, srv *server.Server, _ bool) {
	log.Fatal(http.ListenAndServe(addr, srv))
}
