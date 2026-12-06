// Package wire holds the Snapchat Notify Remote protocol primitives. It must stay byte-for-byte
// compatible with helper/remote-protocol.js on the server.
package wire

import (
	"crypto/ed25519"
	"crypto/hmac"
	"crypto/pbkdf2"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"fmt"
	"strings"
)

const (
	ProtocolMin = 1
	ProtocolMax = 1
	CodeAlpha   = "ABCDEFGHJKMNPQRSTUVWXYZ23456789"
	pbkdfRounds = 200000
)

// Forwardable lists the only event types a server may send.
var Forwardable = []string{"chat", "snap", "calling", "missed_call"}

var b64 = base64.RawURLEncoding

func B64(data []byte) string { return b64.EncodeToString(data) }

func Sha256Hex(data []byte) string {
	sum := sha256.Sum256(data)
	return hex.EncodeToString(sum[:])
}

// NormalizeCode upper-cases the code and drops spaces and dashes.
func NormalizeCode(code string) string {
	return strings.ToUpper(strings.NewReplacer(" ", "", "-", "", "\t", "").Replace(code))
}

func ValidCode(code string) bool {
	code = NormalizeCode(code)
	if len(code) != 8 {
		return false
	}
	for _, char := range code {
		if !strings.ContainsRune(CodeAlpha, char) {
			return false
		}
	}
	return true
}

// PairingProof is HMAC-SHA256 over "pair|<publicKey>" keyed by PBKDF2(code, salt bound to the server
// fingerprint). The code itself never leaves the device.
func PairingProof(code, fingerprint, publicKey string) (string, error) {
	key, err := pbkdf2.Key(sha256.New, NormalizeCode(code), []byte("snapchat-notify-pair-v1|"+fingerprint), pbkdfRounds, 32)
	if err != nil {
		return "", err
	}
	mac := hmac.New(sha256.New, key)
	mac.Write([]byte("pair|" + publicKey))
	return hex.EncodeToString(mac.Sum(nil)), nil
}

// SigningString is the exact byte string that is signed for every authenticated request.
func SigningString(method, path, time, nonce string, body []byte, fingerprint string) string {
	return fmt.Sprintf("snapchat-notify-remote-v1\n%s\n%s\n%s\n%s\n%s\n%s", method, path, time, nonce, Sha256Hex(body), fingerprint)
}

func Sign(key ed25519.PrivateKey, method, path, time, nonce string, body []byte, fingerprint string) string {
	return B64(ed25519.Sign(key, []byte(SigningString(method, path, time, nonce, body, fingerprint))))
}

func NewKeys() (ed25519.PrivateKey, string, error) {
	public, private, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		return nil, "", err
	}
	return private, B64(public), nil
}

func PublicKeyOf(key ed25519.PrivateKey) string {
	return B64(key.Public().(ed25519.PublicKey))
}

func NewNonce() (string, error) {
	raw := make([]byte, 16)
	if _, err := rand.Read(raw); err != nil {
		return "", err
	}
	return B64(raw), nil
}

var ErrBadFingerprint = errors.New("fingerprint must be 64 hex characters")

func CleanFingerprint(value string) (string, error) {
	value = strings.ToLower(strings.NewReplacer(" ", "", ":", "", "-", "").Replace(value))
	if len(value) != 64 {
		return "", ErrBadFingerprint
	}
	if _, err := hex.DecodeString(value); err != nil {
		return "", ErrBadFingerprint
	}
	return value, nil
}

// ShortFingerprint groups the first 24 hex characters in fours, matching the server's display.
func ShortFingerprint(fingerprint string) string {
	if len(fingerprint) < 24 {
		return fingerprint
	}
	groups := make([]string, 0, 6)
	for index := 0; index < 24; index += 4 {
		groups = append(groups, fingerprint[index:index+4])
	}
	return strings.Join(groups, " ")
}

// Event is a validated server event. Only these fields are ever read from the wire.
type Event struct {
	V          int    `json:"v"`
	Type       string `json:"type"`
	ID         string `json:"id"`
	Event      string `json:"event"`
	ObservedAt string `json:"observed_at"`
	SentAt     string `json:"sent_at"`
	Target     string `json:"target"`
	TargetName string `json:"target_name,omitempty"`
}

func isHex(value string, size int) bool {
	if len(value) != size {
		return false
	}
	for _, char := range value {
		if !(char >= '0' && char <= '9' || char >= 'a' && char <= 'f') {
			return false
		}
	}
	return true
}

func isUUID(value string) bool {
	if len(value) != 36 {
		return false
	}
	for index, char := range value {
		switch index {
		case 8, 13, 18, 23:
			if char != '-' {
				return false
			}
		default:
			if !(char >= '0' && char <= '9' || char >= 'a' && char <= 'f' || char >= 'A' && char <= 'F') {
				return false
			}
		}
	}
	return true
}

// Validate re-checks everything that may reach a command's environment.
func (event Event) Validate() error {
	if event.Type != "event" || event.V < 1 {
		return errors.New("not an event")
	}
	if !isUUID(event.ID) || !isHex(event.Target, 32) {
		return errors.New("bad identifier")
	}
	known := false
	for _, name := range Forwardable {
		known = known || name == event.Event
	}
	if !known {
		return errors.New("unknown event type")
	}
	if len(event.TargetName) > 64 || strings.ContainsAny(event.TargetName, "\x00\r\n") {
		return errors.New("bad target name")
	}
	return nil
}
