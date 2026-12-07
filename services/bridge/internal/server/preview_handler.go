package server

import (
	"bytes"
	"encoding/base64"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strings"
	"time"
)

const maxPreviewBodyBytes = 10 * 1024 * 1024 // 10MB cap well inside 16MB E2EE envelope

var blockedPreviewPorts = map[int]bool{
	2375:  true, // Docker Daemon (HTTP)
	2376:  true, // Docker Daemon (TLS)
	2379:  true, // etcd
	3306:  true, // MySQL
	3389:  true, // RDP
	5432:  true, // PostgreSQL
	5900:  true, // VNC
	5984:  true, // CouchDB
	6379:  true, // Redis
	6443:  true, // Kubernetes API
	8500:  true, // Consul
	9090:  true, // Clash / Mihomo Controller / Prometheus
	9097:  true, // Mihomo / Clash Verge Controller
	9200:  true, // Elasticsearch
	11211: true, // Memcached
	11434: true, // Ollama API
	27017: true, // MongoDB
}

var previewHTTPClient = &http.Client{
	Timeout: 15 * time.Second,
	CheckRedirect: func(*http.Request, []*http.Request) error {
		return http.ErrUseLastResponse
	},
}

type previewHTTPReq struct {
	Port       int               `json:"port"`
	Method     string            `json:"method"`
	Path       string            `json:"path"`
	Headers    map[string]string `json:"headers"`
	BodyBase64 string            `json:"bodyBase64"`
}

type previewHTTPResp struct {
	Status     int               `json:"status"`
	Headers    map[string]string `json:"headers"`
	BodyBase64 string            `json:"bodyBase64"`
}

func (s *Server) validatePreviewPort(port int) error {
	if port < 1024 || port > 65535 {
		return fmt.Errorf("端口 %d 不在允许预览范围内 (1024-65535)", port)
	}
	s.mu.RLock()
	selfPort := s.listenPort
	s.mu.RUnlock()
	if port == selfPort || port == 7890 {
		return fmt.Errorf("禁止代理 MeshDesk 自身管理端口 (%d)", port)
	}
	if blockedPreviewPorts[port] {
		return fmt.Errorf("出于安全策略，禁止代理高危数据库/远控端口 (%d)", port)
	}
	return nil
}

func normalizePreviewPath(raw string) string {
	p := strings.TrimSpace(raw)
	if p == "" {
		return "/"
	}
	if !strings.HasPrefix(p, "/") {
		p = "/" + p
	}
	return p
}

func rewritePreviewLocation(loc string, port int) string {
	u, err := url.Parse(loc)
	if err != nil {
		return loc
	}
	host := strings.ToLower(u.Hostname())
	if (host == "127.0.0.1" || host == "localhost" || host == "::1") &&
		(u.Port() == fmt.Sprintf("%d", port)) {
		out := u.EscapedPath()
		if out == "" {
			out = "/"
		}
		if u.RawQuery != "" {
			out += "?" + u.RawQuery
		}
		if u.Fragment != "" {
			out += "#" + u.Fragment
		}
		return out
	}
	return loc
}

func (s *Server) handlePreviewHTTP(w http.ResponseWriter, r *http.Request) {
	var body previewHTTPReq
	if err := readEncryptedJSON(r, &body); err != nil {
		writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}
	if err := s.validatePreviewPort(body.Port); err != nil {
		writePlainJSON(w, http.StatusForbidden, map[string]string{"error": err.Error()})
		return
	}

	method := strings.ToUpper(strings.TrimSpace(body.Method))
	if method == "" {
		method = http.MethodGet
	}
	switch method {
	case http.MethodGet, http.MethodHead, http.MethodPost, http.MethodPut, http.MethodPatch, http.MethodDelete, http.MethodOptions:
	default:
		writePlainJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "unsupported HTTP method"})
		return
	}

	var reqBody io.Reader
	if body.BodyBase64 != "" {
		raw, err := base64.StdEncoding.DecodeString(body.BodyBase64)
		if err != nil {
			writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid bodyBase64"})
			return
		}
		if len(raw) > maxPreviewBodyBytes {
			writePlainJSON(w, http.StatusRequestEntityTooLarge, map[string]string{"error": "request body exceeds 10MB preview limit"})
			return
		}
		reqBody = bytes.NewReader(raw)
	}

	targetURL := fmt.Sprintf("http://127.0.0.1:%d%s", body.Port, normalizePreviewPath(body.Path))
	upReq, err := http.NewRequestWithContext(r.Context(), method, targetURL, reqBody)
	if err != nil {
		writePlainJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}
	for k, v := range body.Headers {
		lk := strings.ToLower(strings.TrimSpace(k))
		if lk == "" || lk == "host" || lk == "content-length" || lk == "connection" || lk == "accept-encoding" {
			continue
		}
		upReq.Header.Set(k, v)
	}
	// Request uncompressed upstream bytes so Go client never needs double decoding
	// and mobile loopback proxy can emit clean Content-Length headers.
	upReq.Header.Set("Accept-Encoding", "identity")

	resp, err := previewHTTPClient.Do(upReq)
	if err != nil {
		writePlainJSON(w, http.StatusBadGateway, map[string]string{
			"error": fmt.Sprintf("电脑本地端口 %d 未启动或拒绝连接 (%v)", body.Port, err),
		})
		return
	}
	defer resp.Body.Close()

	respBytes, err := io.ReadAll(io.LimitReader(resp.Body, maxPreviewBodyBytes+1))
	if err != nil {
		writePlainJSON(w, http.StatusBadGateway, map[string]string{"error": err.Error()})
		return
	}
	if len(respBytes) > maxPreviewBodyBytes {
		writePlainJSON(w, http.StatusBadGateway, map[string]string{"error": "预览响应体超过 10MB 限制"})
		return
	}

	outHeaders := make(map[string]string, len(resp.Header))
	for k, vals := range resp.Header {
		if len(vals) == 0 {
			continue
		}
		lk := strings.ToLower(k)
		if lk == "content-length" || lk == "transfer-encoding" || lk == "connection" || lk == "content-encoding" {
			continue
		}
		val := strings.Join(vals, ", ")
		if lk == "location" {
			val = rewritePreviewLocation(val, body.Port)
		}
		outHeaders[k] = val
	}

	writeEncryptedJSON(w, r, http.StatusOK, previewHTTPResp{
		Status:     resp.StatusCode,
		Headers:    outHeaders,
		BodyBase64: base64.StdEncoding.EncodeToString(respBytes),
	})
}
