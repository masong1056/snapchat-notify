// Package store keeps this device's settings, its private key (in the Keychain on macOS) and the list of recent event ids.
package store

import (
	"bytes"
	"crypto/ed25519"
	"encoding/json"
	"errors"
	"fmt"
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

// Store lives in one folder. Files are 0600 and the folder 0700. The device key goes in Vault when there is one.
type Store struct {
	Dir   string
	Vault Vault
	Warn  func(string) // notices that are not failures (for example a key that stayed in its file)
	mu    sync.Mutex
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

// Vault holds the device key's 32-byte seed somewhere safer than a file (the macOS Keychain). A nil Vault means
// the seed lives in the private device.key file, which is what other systems and tests use.
type Vault interface {
	Get() ([]byte, error) // ErrVaultNotFound when there is no item; any other error means the vault could not be used
	Set(seed []byte) error
	Delete() error
}

var ErrVaultNotFound = errors.New("no key in the vault")

var errNoKey = errors.New("this device has no key yet; pair first")

func (s *Store) warn(message string) {
	if s.Warn != nil {
		s.Warn(message)
	}
}

func (s *Store) fileSeed() []byte {
	seed, err := os.ReadFile(s.path("device.key"))
	if err != nil || len(seed) != ed25519.SeedSize {
		return nil
	}
	return seed
}

// secureRemove overwrites the file with zeros before deleting it. On an SSD or APFS this is best effort, not a
// guarantee that no copy remains.
func secureRemove(path string) error {
	if info, err := os.Stat(path); err == nil && info.Mode().IsRegular() {
		if file, err := os.OpenFile(path, os.O_WRONLY, 0); err == nil {
			_, _ = file.Write(make([]byte, info.Size()))
			_ = file.Sync()
			_ = file.Close()
		}
	}
	err := os.Remove(path)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	return err
}

// moveToVault copies the seed into the vault, reads it back to prove it is really there, and only then removes the
// file. Any failure leaves the file untouched and returns an error, so a working pairing is never lost.
func (s *Store) moveToVault(seed []byte) error {
	if err := s.Vault.Set(seed); err != nil {
		return err
	}
	stored, err := s.Vault.Get()
	if err != nil || !bytes.Equal(stored, seed) {
		return errors.New("the Keychain did not return the key that was just saved")
	}
	return secureRemove(s.path("device.key"))
}

// loadKey returns the device key. With a Vault the Keychain is the home of the key:
//   - found: use it. A leftover file with the same key (an interrupted move) is removed; a file with a different
//     key is left alone, never deleted, and reported.
//   - missing but a valid key file exists: move it in (see moveToVault). If that fails the file key keeps working
//     and a warning is given.
//   - missing and no file: create a new key only when create is set, and store it in the Keychain.
//   - the Keychain cannot be used: an existing file key keeps working with a warning; otherwise an error. A new key
//     is never created and stored somewhere else behind the person's back.
func (s *Store) loadKey(create bool) (ed25519.PrivateKey, error) {
	if s.Vault == nil {
		if seed := s.fileSeed(); seed != nil {
			return ed25519.NewKeyFromSeed(seed), nil
		}
		if !create {
			return nil, errNoKey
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
	file := s.fileSeed()
	stored, err := s.Vault.Get()
	switch {
	case err == nil && len(stored) == ed25519.SeedSize:
		if file != nil {
			if bytes.Equal(file, stored) {
				if removeErr := secureRemove(s.path("device.key")); removeErr != nil {
					s.warn("The key is in the Keychain, but the old key file could not be removed: " + removeErr.Error())
				}
			} else {
				s.warn("A key file and a Keychain key both exist and differ. The Keychain key is used and the file was left in place.")
			}
		}
		return ed25519.NewKeyFromSeed(stored), nil
	case err == nil:
		return nil, errors.New("the key saved in the Keychain is damaged; it was not replaced. Forget this device and pair again")
	case errors.Is(err, ErrVaultNotFound):
		if file != nil {
			if moveErr := s.moveToVault(file); moveErr != nil {
				s.warn("The key could not be moved into the Keychain, so the key file is still used: " + moveErr.Error())
			}
			return ed25519.NewKeyFromSeed(file), nil
		}
		if !create {
			return nil, errNoKey
		}
		key, _, genErr := wire.NewKeys()
		if genErr != nil {
			return nil, genErr
		}
		if setErr := s.Vault.Set(key.Seed()); setErr != nil {
			return nil, fmt.Errorf("the new device key could not be saved in the Keychain: %w", setErr)
		}
		if again, getErr := s.Vault.Get(); getErr != nil || !bytes.Equal(again, key.Seed()) {
			return nil, errors.New("the Keychain did not keep the new device key")
		}
		return key, nil
	default:
		if file != nil {
			s.warn("The Keychain could not be read, so the key file is used for now: " + err.Error())
			return ed25519.NewKeyFromSeed(file), nil
		}
		return nil, fmt.Errorf("the device key could not be read from the Keychain: %w. Nothing was changed", err)
	}
}

// EnsureKey returns this device's key, creating it on first use.
func (s *Store) EnsureKey() (ed25519.PrivateKey, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if err := s.ensure(); err != nil {
		return nil, err
	}
	return s.loadKey(true)
}

// Key returns the existing key, moving an old key file into the Keychain on the way. It never creates one.
func (s *Store) Key() (ed25519.PrivateKey, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.loadKey(false)
}

// DeleteKey erases the private key from the Keychain and from any key file (used by Forget).
func (s *Store) DeleteKey() error {
	s.mu.Lock()
	defer s.mu.Unlock()
	var first error
	if s.Vault != nil {
		if err := s.Vault.Delete(); err != nil && !errors.Is(err, ErrVaultNotFound) {
			first = fmt.Errorf("the key could not be removed from the Keychain: %w", err)
		}
	}
	if err := secureRemove(s.path("device.key")); err != nil && first == nil {
		first = err
	}
	return first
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
