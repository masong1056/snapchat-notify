package wire

import (
	"crypto/ed25519"
	"strings"
	"testing"
)

// Vectors produced by helper/remote-protocol.js with a fixed key (seed of 32 bytes of 0x07).
const (
	vectorPub   = "6kpsY-KcUgq-9VB7Ey7F-ZVHdq6-vnuSQh7qaRRG0iw"
	vectorProof = "079cc0b1bf15cb0aa7a0a79e87989264c5cd874433822a9ff4b4da9fa96106a0"
	vectorSig   = "FUotc0pr_FNIkK6k8YVWTRtKK_j90OIL53OQDm4Gp8ZvghnaECQ03330hIkTy87R0xodf5jKC3OUDSCdUwNaBg"
)

func fixedKey() ed25519.PrivateKey {
	seed := make([]byte, 32)
	for index := range seed {
		seed[index] = 7
	}
	return ed25519.NewKeyFromSeed(seed)
}

func TestPublicKeyMatchesServerVector(t *testing.T) {
	if got := PublicKeyOf(fixedKey()); got != vectorPub {
		t.Fatalf("public key %s", got)
	}
}

func TestPairingProofMatchesServer(t *testing.T) {
	proof, err := PairingProof("abcd-2345", strings.Repeat("f", 64), vectorPub)
	if err != nil || proof != vectorProof {
		t.Fatalf("proof %q err %v", proof, err)
	}
	other, _ := PairingProof("abcd-2346", strings.Repeat("f", 64), vectorPub)
	if other == proof {
		t.Fatal("different code must change the proof")
	}
	bound, _ := PairingProof("abcd-2345", strings.Repeat("e", 64), vectorPub)
	if bound == proof {
		t.Fatal("proof must be bound to the fingerprint")
	}
}

func TestSignatureMatchesServer(t *testing.T) {
	got := Sign(fixedKey(), "POST", "/v1/status", "1700000000", "nonce-1234567890a", []byte(`{"a":1}`), strings.Repeat("e", 64))
	if got != vectorSig {
		t.Fatalf("signature %s", got)
	}
}

func TestCodeValidation(t *testing.T) {
	for code, want := range map[string]bool{"ABCD-2345": true, "abcd2345": true, "ABCD 2345": true, "ABCD-234": false, "ABCD-2341": false, "ABCI-2345": false, "ABCD-2O45": false} {
		if ValidCode(code) != want {
			t.Errorf("%q expected %v", code, want)
		}
	}
}

func TestEventValidationRejectsBadFields(t *testing.T) {
	good := Event{V: 1, Type: "event", ID: "11111111-1111-4111-8111-111111111111", Event: "snap", Target: strings.Repeat("a", 32)}
	if err := good.Validate(); err != nil {
		t.Fatal(err)
	}
	for name, mutate := range map[string]func(*Event){
		"type":       func(e *Event) { e.Event = "typing" },
		"id":         func(e *Event) { e.ID = "x" },
		"target":     func(e *Event) { e.Target = "ZZ" },
		"name":       func(e *Event) { e.TargetName = "a\nb" },
		"kind":       func(e *Event) { e.Type = "command" },
		"long name":  func(e *Event) { e.TargetName = strings.Repeat("a", 65) },
		"no version": func(e *Event) { e.V = 0 },
	} {
		bad := good
		mutate(&bad)
		if bad.Validate() == nil {
			t.Errorf("%s should be rejected", name)
		}
	}
}

func TestFingerprintCleaning(t *testing.T) {
	fingerprint := strings.Repeat("ab", 32)
	if got, err := CleanFingerprint(strings.ToUpper(fingerprint)); err != nil || got != fingerprint {
		t.Fatal("should normalise")
	}
	if _, err := CleanFingerprint("abc"); err == nil {
		t.Fatal("short fingerprint must fail")
	}
	if ShortFingerprint(fingerprint) != "abab abab abab abab abab abab" {
		t.Fatal(ShortFingerprint(fingerprint))
	}
}
