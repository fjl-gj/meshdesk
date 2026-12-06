package main

import (
	"crypto/hmac"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"encoding/json"
	"errors"
	"strings"
	"time"
)

const relayTokenPrefix = "mdk1."

type TokenClaims struct {
	UID      string `json:"uid"`
	Plan     string `json:"plan,omitempty"`
	Exp      int64  `json:"exp"`
	MaxNodes int    `json:"max_nodes,omitempty"`
}

func computeTokenMAC(signingKey, encodedPayload string) string {
	mac := hmac.New(sha256.New, []byte(signingKey))
	_, _ = mac.Write([]byte(relayTokenPrefix + encodedPayload))
	return base64.RawURLEncoding.EncodeToString(mac.Sum(nil))
}

// IssueRelayToken mints a stateless HMAC-SHA256 managed relay token (mdk1.<payload>.<sig>).
func IssueRelayToken(signingKey string, claims TokenClaims) (string, error) {
	key := strings.TrimSpace(signingKey)
	if key == "" {
		return "", errors.New("signing key is required")
	}
	claims.UID = strings.TrimSpace(claims.UID)
	if claims.UID == "" {
		return "", errors.New("uid is required")
	}
	if claims.Plan == "" {
		claims.Plan = "pro"
	}
	if claims.MaxNodes <= 0 {
		claims.MaxNodes = 3
	}
	if claims.Exp <= 0 {
		claims.Exp = time.Now().Add(30 * 24 * time.Hour).Unix()
	}
	raw, err := json.Marshal(claims)
	if err != nil {
		return "", err
	}
	enc := base64.RawURLEncoding.EncodeToString(raw)
	sig := computeTokenMAC(key, enc)
	return relayTokenPrefix + enc + "." + sig, nil
}

// VerifyRelayToken validates a managed relay token and returns a machine-readable error code.
func VerifyRelayToken(signingKey, token string, now time.Time) (TokenClaims, string, error) {
	var zero TokenClaims
	key := strings.TrimSpace(signingKey)
	tok := strings.TrimSpace(token)
	if key == "" || !strings.HasPrefix(tok, relayTokenPrefix) {
		return zero, "invalid_token", errors.New("官方中继凭证无效")
	}
	rest := strings.TrimPrefix(tok, relayTokenPrefix)
	parts := strings.Split(rest, ".")
	if len(parts) != 2 || parts[0] == "" || parts[1] == "" {
		return zero, "invalid_token", errors.New("官方中继凭证格式错误")
	}
	expectedSig := computeTokenMAC(key, parts[0])
	if subtle.ConstantTimeCompare([]byte(parts[1]), []byte(expectedSig)) != 1 {
		return zero, "invalid_token", errors.New("官方中继凭证签名校验失败")
	}
	payloadBytes, err := base64.RawURLEncoding.DecodeString(parts[0])
	if err != nil {
		return zero, "invalid_token", errors.New("官方中继凭证解码失败")
	}
	var claims TokenClaims
	if err := json.Unmarshal(payloadBytes, &claims); err != nil || strings.TrimSpace(claims.UID) == "" {
		return zero, "invalid_token", errors.New("官方中继凭证内容损坏")
	}
	if claims.MaxNodes <= 0 {
		claims.MaxNodes = 1
	}
	if claims.Plan == "" {
		claims.Plan = "pro"
	}
	if claims.Exp > 0 && now.Unix() > claims.Exp {
		return claims, "token_expired", errors.New("官方中继凭证已到期，请续费或切换自建/局域网模式")
	}
	return claims, "", nil
}
