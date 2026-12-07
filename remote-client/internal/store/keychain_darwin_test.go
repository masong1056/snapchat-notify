//go:build darwin

package store

import (
	"bytes"
	"errors"
	"os"
	"strings"
	"testing"
)

// Runs against the real login keychain. Opt in with SNAP_REMOTE_KEYCHAIN_TEST=1; it uses a throwaway item and removes it.
func TestRealKeychainRoundTrip(t *testing.T) {
	if os.Getenv("SNAP_REMOTE_KEYCHAIN_TEST") != "1" {
		t.Skip("set SNAP_REMOTE_KEYCHAIN_TEST=1 to use the real Keychain")
	}
	k := &keychain{service: "com.snapchat-notify.remote.test-" + strings.ReplaceAll(t.Name(), "/", "-"), account: accountFor(t.TempDir())}
	t.Cleanup(func() { _ = k.Delete() })
	if _, err := k.Get(); !errors.Is(err, ErrVaultNotFound) {
		t.Fatalf("expected not found, got %v", err)
	}
	if err := k.Set(seedOf(0xAB)); err != nil {
		t.Fatal(err)
	}
	got, err := k.Get()
	if err != nil || !bytes.Equal(got, seedOf(0xAB)) {
		t.Fatalf("round trip failed: %v", err)
	}
	if err := k.Set(seedOf(0xCD)); err != nil { // replacing works
		t.Fatal(err)
	}
	if got, _ := k.Get(); !bytes.Equal(got, seedOf(0xCD)) {
		t.Fatal("update did not stick")
	}
	if err := k.Delete(); err != nil {
		t.Fatal(err)
	}
	if _, err := k.Get(); !errors.Is(err, ErrVaultNotFound) {
		t.Fatalf("expected not found after delete, got %v", err)
	}

	// The whole migration against the real Keychain.
	s := &Store{Dir: t.TempDir(), Vault: k}
	writeSeedFile(t, s, seedOf(0x11))
	key, err := s.Key()
	if err != nil || !bytes.Equal(key.Seed(), seedOf(0x11)) || fileExists(s) {
		t.Fatalf("migration failed: %v", err)
	}
}
