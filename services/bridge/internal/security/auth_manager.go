package security

import (
	"crypto/ecdh"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sync"
	"time"

	"github.com/chrisfang/antigravity-remote-bridge/internal/e2ee"
)

type PairedDevice struct {
	ID         string    `json:"id"`
	Name       string    `json:"name"`
	SharedKey  string    `json:"sharedKey"`
	PairedAt   time.Time `json:"pairedAt"`
	LastSeenAt time.Time `json:"lastSeenAt"`
}

type AuthManager struct {
	mu          sync.RWMutex
	dataDir     string
	privKey     *ecdh.PrivateKey
	devices     map[string]*PairedDevice
	pairCode    string
	pairExpires time.Time
}

func NewAuthManager(dataDir string) (*AuthManager, error) {
	if err := os.MkdirAll(dataDir, 0o700); err != nil {
		return nil, err
	}
	priv, err := loadOrCreateBridgeKey(filepath.Join(dataDir, "bridge_key.json"))
	if err != nil {
		return nil, err
	}
	m := &AuthManager{
		dataDir: dataDir,
		privKey: priv,
		devices: make(map[string]*PairedDevice),
	}
	m.loadDevices()
	return m, nil
}

func (m *AuthManager) PublicKeyB64() string {
	return e2ee.EncodeKey(m.privKey.PublicKey().Bytes())
}

func (m *AuthManager) IssuePairCode(ttl time.Duration) (string, time.Time) {
	m.mu.Lock()
	defer m.mu.Unlock()
	buf := make([]byte, 16)
	_, _ = rand.Read(buf)
	m.pairCode = hex.EncodeToString(buf)
	m.pairExpires = time.Now().Add(ttl)
	return m.pairCode, m.pairExpires
}

func (m *AuthManager) CompletePairing(deviceID, deviceName, clientPub, code, proof string) (*PairedDevice, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.pairCode == "" || time.Now().After(m.pairExpires) {
		m.pairCode = ""
		return nil, errors.New("配对码已过期，请在电脑端刷新配对码")
	}
	if code != m.pairCode {
		return nil, errors.New("配对码无效")
	}
	shared, err := e2ee.DeriveSharedKey(m.privKey, clientPub, code)
	if err != nil {
		return nil, fmt.Errorf("密钥协商失败: %w", err)
	}
	msg := fmt.Sprintf("pair:%s:%s", deviceID, code)
	if !e2ee.VerifyProof(shared, msg, proof) {
		return nil, errors.New("密钥校验签名失败")
	}
	// One-time code burned immediately on success.
	m.pairCode = ""
	now := time.Now()
	dev := &PairedDevice{
		ID:         deviceID,
		Name:       deviceName,
		SharedKey:  e2ee.EncodeKey(shared),
		PairedAt:   now,
		LastSeenAt: now,
	}
	m.devices[deviceID] = dev
	_ = m.saveDevicesLocked()
	return dev, nil
}

func (m *AuthManager) SharedKey(deviceID string) ([]byte, bool) {
	m.mu.RLock()
	dev, ok := m.devices[deviceID]
	m.mu.RUnlock()
	if !ok {
		return nil, false
	}
	raw, err := e2ee.DecodeKey(dev.SharedKey)
	return raw, err == nil
}

func (m *AuthManager) ListDevices() []*PairedDevice {
	m.mu.RLock()
	defer m.mu.RUnlock()
	out := make([]*PairedDevice, 0, len(m.devices))
	for _, d := range m.devices {
		cp := *d
		cp.SharedKey = ""
		out = append(out, &cp)
	}
	return out
}

func (m *AuthManager) Revoke(deviceID string) bool {
	m.mu.Lock()
	defer m.mu.Unlock()
	if _, ok := m.devices[deviceID]; !ok {
		return false
	}
	delete(m.devices, deviceID)
	_ = m.saveDevicesLocked()
	return true
}

func loadOrCreateBridgeKey(path string) (*ecdh.PrivateKey, error) {
	if raw, err := os.ReadFile(path); err == nil {
		var obj struct{ Priv string }
		if json.Unmarshal(raw, &obj) == nil && obj.Priv != "" {
			if k, err := e2ee.ParsePrivateKey(obj.Priv); err == nil {
				return k, nil
			}
		}
	}
	k, err := e2ee.GenerateKeyPair()
	if err != nil {
		return nil, err
	}
	raw, _ := json.Marshal(map[string]string{"priv": e2ee.EncodeKey(k.Bytes())})
	_ = os.WriteFile(path, raw, 0o600)
	return k, nil
}

func (m *AuthManager) loadDevices() {
	raw, err := os.ReadFile(filepath.Join(m.dataDir, "devices.json"))
	if err != nil {
		return
	}
	var list []*PairedDevice
	if json.Unmarshal(raw, &list) == nil {
		for _, d := range list {
			m.devices[d.ID] = d
		}
	}
}

func (m *AuthManager) saveDevicesLocked() error {
	list := make([]*PairedDevice, 0, len(m.devices))
	for _, d := range m.devices {
		list = append(list, d)
	}
	raw, _ := json.MarshalIndent(list, "", "  ")
	return os.WriteFile(filepath.Join(m.dataDir, "devices.json"), raw, 0o600)
}
