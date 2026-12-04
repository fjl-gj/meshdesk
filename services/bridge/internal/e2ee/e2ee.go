package e2ee

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/ecdh"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"errors"
	"fmt"
)

const hkdfInfo = "meshdesk-e2ee-v1"

// Envelope represents an AES-256-GCM encrypted payload.
type Envelope struct {
	V int    `json:"v"`
	N string `json:"n"` // 12-byte nonce, base64url no padding
	C string `json:"c"` // ciphertext + 16-byte tag, base64url no padding
}

func GenerateKeyPair() (*ecdh.PrivateKey, error) {
	return ecdh.X25519().GenerateKey(rand.Reader)
}

func ParsePrivateKey(b64 string) (*ecdh.PrivateKey, error) {
	raw, err := base64.RawURLEncoding.DecodeString(b64)
	if err != nil {
		return nil, err
	}
	return ecdh.X25519().NewPrivateKey(raw)
}

func EncodeKey(raw []byte) string {
	return base64.RawURLEncoding.EncodeToString(raw)
}

func DecodeKey(b64 string) ([]byte, error) {
	return base64.RawURLEncoding.DecodeString(b64)
}

// DeriveSharedKey performs X25519 ECDH + HKDF-SHA256 (RFC 5869, 1 block = 32B).
func DeriveSharedKey(priv *ecdh.PrivateKey, peerPubB64, salt string) ([]byte, error) {
	pubBytes, err := DecodeKey(peerPubB64)
	if err != nil {
		return nil, fmt.Errorf("invalid peer pubkey: %w", err)
	}
	peerPub, err := ecdh.X25519().NewPublicKey(pubBytes)
	if err != nil {
		return nil, fmt.Errorf("parse peer pubkey: %w", err)
	}
	secret, err := priv.ECDH(peerPub)
	if err != nil {
		return nil, err
	}
	// HKDF-Extract
	ext := hmac.New(sha256.New, []byte(salt))
	ext.Write(secret)
	prk := ext.Sum(nil)

	// HKDF-Expand (T(1) = HMAC-Hash(PRK, info || 0x01))
	exp := hmac.New(sha256.New, prk)
	exp.Write([]byte(hkdfInfo))
	exp.Write([]byte{0x01})
	return exp.Sum(nil), nil
}

func ComputeProof(key []byte, message string) string {
	mac := hmac.New(sha256.New, key)
	mac.Write([]byte(message))
	return EncodeKey(mac.Sum(nil))
}

func VerifyProof(key []byte, message, proofB64 string) bool {
	expected := ComputeProof(key, message)
	return hmac.Equal([]byte(expected), []byte(proofB64))
}

func Encrypt(key, plaintext, aad []byte) (Envelope, error) {
	block, err := aes.NewCipher(key)
	if err != nil {
		return Envelope{}, err
	}
	gcm, err := cipher.NewGCM(block)
	if err != nil {
		return Envelope{}, err
	}
	nonce := make([]byte, gcm.NonceSize())
	if _, err := rand.Read(nonce); err != nil {
		return Envelope{}, err
	}
	ct := gcm.Seal(nil, nonce, plaintext, aad)
	return Envelope{V: 1, N: EncodeKey(nonce), C: EncodeKey(ct)}, nil
}

func Decrypt(key []byte, env Envelope, aad []byte) ([]byte, error) {
	if env.V != 1 {
		return nil, errors.New("unsupported envelope version")
	}
	nonce, err := DecodeKey(env.N)
	if err != nil {
		return nil, err
	}
	ct, err := DecodeKey(env.C)
	if err != nil {
		return nil, err
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, err
	}
	gcm, err := cipher.NewGCM(block)
	if err != nil {
		return nil, err
	}
	if len(nonce) != gcm.NonceSize() {
		return nil, errors.New("invalid nonce length")
	}
	return gcm.Open(nil, nonce, ct, aad)
}
