package server

import (
	"encoding/json"
	"fmt"
	"io"
	"net/http"

	"github.com/fjl-gj/meshdesk/services/bridge/internal/e2ee"
)

const maxEncryptedBodyBytes = 16 << 20 // 16MB cap (covers 8MB base64 upload + envelope)

func reqCrypto(r *http.Request) ([]byte, []byte) {
	key, _ := r.Context().Value(ctxSharedKey).([]byte)
	aad, _ := r.Context().Value(ctxReqAAD).([]byte)
	return key, aad
}

func readEncryptedJSON(r *http.Request, dst any) error {
	key, aad := reqCrypto(r)
	var env e2ee.Envelope
	limited := io.LimitReader(r.Body, maxEncryptedBodyBytes)
	if err := json.NewDecoder(limited).Decode(&env); err != nil {
		return fmt.Errorf("invalid encrypted envelope")
	}
	plain, err := e2ee.Decrypt(key, env, aad)
	if err != nil {
		return fmt.Errorf("e2ee decrypt failed")
	}
	return json.Unmarshal(plain, dst)
}

func writeEncryptedJSON(w http.ResponseWriter, r *http.Request, status int, payload any) {
	key, aad := reqCrypto(r)
	plain, err := json.Marshal(payload)
	if err != nil {
		writePlainJSON(w, http.StatusInternalServerError, map[string]string{"error": "marshal failed"})
		return
	}
	env, err := e2ee.Encrypt(key, plain, aad)
	if err != nil {
		writePlainJSON(w, http.StatusInternalServerError, map[string]string{"error": "encrypt failed"})
		return
	}
	writePlainJSON(w, status, env)
}
