package e2ee

import (
	"bytes"
	"testing"
)

func TestDecryptRejectsMalformedNonceLengthWithoutPanic(t *testing.T) {
	key := bytes.Repeat([]byte{0x11}, 32)
	env := Envelope{
		V: 1,
		N: EncodeKey([]byte{0x01, 0x02}), // 2 bytes instead of 12
		C: EncodeKey([]byte("ciphertext")),
	}
	if _, err := Decrypt(key, env, []byte("aad")); err == nil {
		t.Fatalf("expected error for malformed nonce length, got nil")
	}
}
