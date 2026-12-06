package store

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/masong1056/snapchat-notify/remote-client/internal/runner"
	"github.com/masong1056/snapchat-notify/remote-client/internal/wire"
)

func TestConfigAndKeyArePrivate(t *testing.T) {
	s := &Store{Dir: filepath.Join(t.TempDir(), "data")}
	first, err := s.EnsureKey()
	if err != nil {
		t.Fatal(err)
	}
	second, _ := s.EnsureKey()
	if string(first) != string(second) {
		t.Fatal("the key must be stable")
	}
	if err := s.Save(Config{Commands: []runner.Command{{ID: "a", Label: "A"}}}); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"device.key", "config.json"} {
		info, err := os.Stat(filepath.Join(s.Dir, name))
		if err != nil || info.Mode().Perm() != 0o600 {
			t.Errorf("%s must be 0600: %v", name, err)
		}
	}
	if info, _ := os.Stat(s.Dir); info.Mode().Perm() != 0o700 {
		t.Error("folder must be 0700")
	}
	loaded, err := s.Load()
	if err != nil || len(loaded.Commands) != 1 {
		t.Fatal("load failed")
	}
	if err := s.DeleteKey(); err != nil {
		t.Fatal(err)
	}
	if _, err := s.Key(); err == nil {
		t.Fatal("key should be gone")
	}
}

func TestDamagedConfigIsReported(t *testing.T) {
	s := &Store{Dir: t.TempDir()}
	_ = os.WriteFile(filepath.Join(s.Dir, "config.json"), []byte("{nope"), 0o600)
	if _, err := s.Load(); err == nil {
		t.Fatal("a damaged config must be an error")
	}
}

func TestSeenDropsDuplicatesAndStaleEvents(t *testing.T) {
	now := time.Date(2026, 1, 1, 12, 0, 0, 0, time.UTC)
	seen := NewSeen()
	seen.Now = func() time.Time { return now }
	event := wire.Event{ID: "11111111-1111-4111-8111-111111111111", SentAt: now.Add(-5 * time.Second).Format(time.RFC3339Nano)}
	if !seen.Fresh(event) || seen.Fresh(event) {
		t.Fatal("an event must run exactly once")
	}
	old := wire.Event{ID: "22222222-2222-4222-8222-222222222222", SentAt: now.Add(-3 * time.Minute).Format(time.RFC3339Nano)}
	future := wire.Event{ID: "33333333-3333-4333-8333-333333333333", SentAt: now.Add(3 * time.Minute).Format(time.RFC3339Nano)}
	bad := wire.Event{ID: "44444444-4444-4444-8444-444444444444", SentAt: strings.Repeat("x", 5)}
	if seen.Fresh(old) || seen.Fresh(future) || seen.Fresh(bad) {
		t.Fatal("stale, future and unreadable events must be dropped")
	}
}

func TestListenerStateIsPrivateAndHoldsOnlyStateText(t *testing.T) {
	s := &Store{Dir: filepath.Join(t.TempDir(), "data")}
	s.WriteListenerState("connected", "")
	s.WriteListenerState("unreachable", "Cannot reach the server.")
	data, err := os.ReadFile(filepath.Join(s.Dir, "state.json"))
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(data), `"state":"unreachable"`) || !strings.Contains(string(data), "updatedAt") {
		t.Fatalf("unexpected state file: %s", data)
	}
	if info, _ := os.Stat(filepath.Join(s.Dir, "state.json")); info.Mode().Perm() != 0o600 {
		t.Fatal("state.json must be 0600")
	}
}
