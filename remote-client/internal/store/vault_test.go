package store

import (
	"bytes"
	"crypto/ed25519"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

type fakeVault struct {
	seed      []byte
	getErr    error
	setErr    error
	lose      bool // Set reports success but keeps nothing
	deleteErr error
	sets      int
}

func (v *fakeVault) Get() ([]byte, error) {
	if v.getErr != nil {
		return nil, v.getErr
	}
	if v.seed == nil {
		return nil, ErrVaultNotFound
	}
	return append([]byte(nil), v.seed...), nil
}

func (v *fakeVault) Set(seed []byte) error {
	v.sets++
	if v.setErr != nil {
		return v.setErr
	}
	if !v.lose {
		v.seed = append([]byte(nil), seed...)
	}
	return nil
}

func (v *fakeVault) Delete() error {
	if v.deleteErr != nil {
		return v.deleteErr
	}
	v.seed = nil
	return nil
}

func vaultStore(t *testing.T, v Vault) (*Store, *[]string) {
	t.Helper()
	notices := &[]string{}
	s := &Store{Dir: t.TempDir(), Vault: v, Warn: func(m string) { *notices = append(*notices, m) }}
	return s, notices
}

func writeSeedFile(t *testing.T, s *Store, seed []byte) {
	t.Helper()
	if err := os.WriteFile(filepath.Join(s.Dir, "device.key"), seed, 0o600); err != nil {
		t.Fatal(err)
	}
}

func seedOf(b byte) []byte { return bytes.Repeat([]byte{b}, ed25519.SeedSize) }

func fileExists(s *Store) bool {
	_, err := os.Stat(filepath.Join(s.Dir, "device.key"))
	return err == nil
}

func TestNewKeyGoesToVaultAndNotToDisk(t *testing.T) {
	v := &fakeVault{}
	s, _ := vaultStore(t, v)
	key, err := s.EnsureKey()
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(v.seed, key.Seed()) || fileExists(s) {
		t.Fatalf("the key should be in the vault only (file present: %v)", fileExists(s))
	}
	again, err := s.Key()
	if err != nil || !bytes.Equal(again.Seed(), key.Seed()) {
		t.Fatalf("the same key should come back: %v", err)
	}
}

func TestExistingKeyFileMovesToVaultWithTheSameKey(t *testing.T) {
	v := &fakeVault{}
	s, notices := vaultStore(t, v)
	writeSeedFile(t, s, seedOf(7))
	key, err := s.Key() // any command migrates, not only pairing
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(key.Seed(), seedOf(7)) || !bytes.Equal(v.seed, seedOf(7)) {
		t.Fatal("the pairing key must not change when it moves")
	}
	if fileExists(s) || len(*notices) != 0 {
		t.Fatalf("the file should be gone with no warning (file present: %v, notices: %v)", fileExists(s), *notices)
	}
}

func TestFailedMoveKeepsTheFileAndTheKey(t *testing.T) {
	for name, v := range map[string]*fakeVault{
		"save refused":       {setErr: errors.New("denied")},
		"save did not stick": {lose: true},
	} {
		t.Run(name, func(t *testing.T) {
			s, notices := vaultStore(t, v)
			writeSeedFile(t, s, seedOf(9))
			key, err := s.Key()
			if err != nil || !bytes.Equal(key.Seed(), seedOf(9)) {
				t.Fatalf("the file key must keep working: %v", err)
			}
			if !fileExists(s) || len(*notices) != 1 {
				t.Fatalf("the file must stay and one notice be given (file present: %v, notices: %v)", fileExists(s), *notices)
			}
		})
	}
}

func TestUnreadableVaultNeverRegeneratesTheKey(t *testing.T) {
	v := &fakeVault{getErr: errors.New("locked")}
	s, _ := vaultStore(t, v)
	if _, err := s.EnsureKey(); err == nil || !strings.Contains(err.Error(), "Keychain") {
		t.Fatalf("expected a clear Keychain error, got %v", err)
	}
	if v.sets != 0 || fileExists(s) {
		t.Fatal("no key may be created or written while the Keychain cannot be read")
	}
	if _, err := s.Key(); err == nil {
		t.Fatal("expected an error")
	}
	// With an old file key the pairing keeps working, with a notice.
	writeSeedFile(t, s, seedOf(3))
	key, err := s.Key()
	if err != nil || !bytes.Equal(key.Seed(), seedOf(3)) {
		t.Fatalf("the file key should be used while the vault is unreadable: %v", err)
	}
	if v.sets != 0 {
		t.Fatal("nothing should be saved while the vault cannot be read")
	}
}

func TestFailedSaveOfNewKeyIsAnError(t *testing.T) {
	v := &fakeVault{setErr: errors.New("denied")}
	s, _ := vaultStore(t, v)
	if _, err := s.EnsureKey(); err == nil || fileExists(s) {
		t.Fatalf("expected an error and no file key, got %v (file present: %v)", err, fileExists(s))
	}
	lost := &fakeVault{lose: true}
	s, _ = vaultStore(t, lost)
	if _, err := s.EnsureKey(); err == nil {
		t.Fatal("a key the vault did not keep must not be used")
	}
}

func TestKeyInVaultWinsOverADifferentFile(t *testing.T) {
	v := &fakeVault{seed: seedOf(1)}
	s, notices := vaultStore(t, v)
	writeSeedFile(t, s, seedOf(2))
	key, err := s.Key()
	if err != nil || !bytes.Equal(key.Seed(), seedOf(1)) {
		t.Fatalf("the vault key should be used: %v", err)
	}
	if !fileExists(s) || len(*notices) != 1 {
		t.Fatal("a file with a different key must be kept and reported, never deleted")
	}
}

func TestLeftoverFileWithTheSameKeyIsCleanedUp(t *testing.T) {
	v := &fakeVault{seed: seedOf(5)}
	s, _ := vaultStore(t, v)
	writeSeedFile(t, s, seedOf(5))
	if _, err := s.Key(); err != nil || fileExists(s) {
		t.Fatalf("an interrupted move should finish (err %v, file present %v)", err, fileExists(s))
	}
}

func TestDamagedVaultKeyIsNotReplaced(t *testing.T) {
	v := &fakeVault{seed: []byte("short")}
	s, _ := vaultStore(t, v)
	if _, err := s.EnsureKey(); err == nil || !bytes.Equal(v.seed, []byte("short")) {
		t.Fatal("a damaged item must be reported, not overwritten")
	}
}

func TestDeleteKeyRemovesVaultAndFile(t *testing.T) {
	v := &fakeVault{seed: seedOf(4)}
	s, _ := vaultStore(t, v)
	writeSeedFile(t, s, seedOf(4))
	if err := s.DeleteKey(); err != nil {
		t.Fatal(err)
	}
	if v.seed != nil || fileExists(s) {
		t.Fatal("both copies must be gone")
	}
	if err := s.DeleteKey(); err != nil {
		t.Fatalf("deleting twice is fine: %v", err)
	}
	v.deleteErr = errors.New("locked")
	if err := s.DeleteKey(); err == nil {
		t.Fatal("a failed Keychain delete must be reported")
	}
}

func TestSecureRemoveOverwritesThenDeletes(t *testing.T) {
	path := filepath.Join(t.TempDir(), "x")
	if err := os.WriteFile(path, seedOf(8), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := secureRemove(path); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(path); err == nil {
		t.Fatal("file should be gone")
	}
	if err := secureRemove(path); err != nil {
		t.Fatalf("a missing file is fine: %v", err)
	}
}
