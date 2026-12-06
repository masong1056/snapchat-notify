// Package store keeps this device's settings, its private key and the list of recent event ids.
package store

import (
	"crypto/ed25519"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"sync"
	"time"

	"github.com/masong1056/snapchat-notify/remote-client/internal/runner"
	"github.com/masong1056/snapchat-notify/remote-client/internal/wire"
)

type Server struct {
	Address     string `json:"address"`
	Fingerprint string `json:"fingerprint"`
	DeviceID    string `json:"deviceId"`
	Nickname    string `json:"nickname"`
}

type Config struct {
	Version  int              `json:"version"`
	Server   *Server          `json:"server,omitempty"`
	Commands []runner.Command `json:"commands"`
}

// Store lives in one folder. Files are 0600 and the folder 0700.
type Store struct {
	Dir string
	mu  sync.Mutex
}

func (s *Store) ensure() error { return os.MkdirAll(s.Dir, 0o700) }

func (s *Store) path(name string) string { return filepath.Join(s.Dir, name) }

func writeAtomic(path string, data []byte) error {
	temp := path + ".tmp"
	if err := os.WriteFile(temp, data, 0o600); err != nil {
		return err
	}
	return os.Rename(temp, path)
}

func (s *Store) Load() (Config, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	config := Config{Version: 1}
	data, err := os.ReadFile(s.path("config.json"))
	if errors.Is(err, os.ErrNotExist) {
		return config, nil
	}
	if err != nil {
		return config, err
	}
	if err := json.Unmarshal(data, &config); err != nil {
		return Config{Version: 1}, errors.New("config.json is damaged")
	}
	return config, nil
}

func (s *Store) Save(config Config) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if err := s.ensure(); err != nil {
		return err
	}
	config.Version = 1
	data, _ := json.MarshalIndent(config, "", "  ")
	return writeAtomic(s.path("config.json"), data)
}

// ListenerState is what the listener last reported. The macOS app reads it; it holds no names, paths or secrets.
type ListenerState struct {
	State     string `json:"state"`
	Detail    string `json:"detail,omitempty"`
	UpdatedAt string `json:"updatedAt"`
}

// WriteListenerState records the listener's latest state (best effort).
func (s *Store) WriteListenerState(state, detail string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.ensure() != nil {
		return
	}
	data, _ := json.Marshal(ListenerState{State: state, Detail: detail, UpdatedAt: time.Now().UTC().Format(time.RFC3339)})
	_ = writeAtomic(s.path("state.json"), data)
}

// EnsureKey returns this device's key, creating it on first use. The seed is stored in a 0600 file.
// (The macOS app can move this into the Keychain later; the file is the cross-platform baseline.)
func (s *Store) EnsureKey() (ed25519.PrivateKey, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if err := s.ensure(); err != nil {
		return nil, err
	}
	if seed, err := os.ReadFile(s.path("device.key")); err == nil && len(seed) == ed25519.SeedSize {
		return ed25519.NewKeyFromSeed(seed), nil
	}
	key, _, err := wire.NewKeys()
	if err != nil {
		return nil, err
	}
	if err := writeAtomic(s.path("device.key"), key.Seed()); err != nil {
		return nil, err
	}
	return key, nil
}

func (s *Store) Key() (ed25519.PrivateKey, error) {
	seed, err := os.ReadFile(s.path("device.key"))
	if err != nil || len(seed) != ed25519.SeedSize {
		return nil, errors.New("this device has no key yet; pair first")
	}
	return ed25519.NewKeyFromSeed(seed), nil
}

// DeleteKey erases the private key (used by Forget).
func (s *Store) DeleteKey() error {
	err := os.Remove(s.path("device.key"))
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	return err
}

// Seen remembers recent event ids so the same event is never run twice, and drops events that are too old.
type Seen struct {
	mu  sync.Mutex
	ids map[string]time.Time
	Max time.Duration
	Now func() time.Time
}

func NewSeen() *Seen {
	return &Seen{ids: map[string]time.Time{}, Max: 120 * time.Second, Now: time.Now}
}

// Fresh returns true exactly once for each recent event.
func (s *Seen) Fresh(event wire.Event) bool {
	sent, err := time.Parse(time.RFC3339Nano, event.SentAt)
	if err != nil {
		return false
	}
	now := s.Now()
	if now.Sub(sent) > s.Max || sent.Sub(now) > s.Max {
		return false
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	for id, at := range s.ids {
		if now.Sub(at) > 10*time.Minute {
			delete(s.ids, id)
		}
	}
	if _, dup := s.ids[event.ID]; dup {
		return false
	}
	s.ids[event.ID] = now
	return true
}
