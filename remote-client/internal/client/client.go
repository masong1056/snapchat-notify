// Package client talks to a Snapchat Notify server over its pinned, self-signed HTTPS endpoint.
package client

import (
	"bytes"
	"context"
	"crypto/ed25519"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"strconv"
	"sync"
	"time"

	"github.com/masong1056/snapchat-notify/remote-client/internal/wire"
)

// Observed receives the fingerprint of whatever certificate the server presented.
type Observed struct {
	mu          sync.Mutex
	fingerprint string
}

func (o *Observed) set(value string) { o.mu.Lock(); o.fingerprint = value; o.mu.Unlock() }
func (o *Observed) Get() string      { o.mu.Lock(); defer o.mu.Unlock(); return o.fingerprint }

// NewHTTP returns a client that never consults system roots. With a fingerprint it accepts only that
// exact certificate. With an empty fingerprint it accepts the first certificate it sees and records it in
// observed: that is only for the pairing step, where the person compares the fingerprint by eye and the
// pairing proof is bound to it.
func NewHTTP(fingerprint string, observed *Observed, timeout time.Duration) *http.Client {
	config := &tls.Config{
		MinVersion:         tls.VersionTLS13,
		InsecureSkipVerify: true, // replaced by VerifyPeerCertificate below; there is no CA to check
		VerifyPeerCertificate: func(raw [][]byte, _ [][]*x509.Certificate) error {
			if len(raw) == 0 {
				return errors.New("server sent no certificate")
			}
			// Parsing proves this Go version accepts the server's hand-built certificate.
			cert, err := x509.ParseCertificate(raw[0])
			if err != nil {
				return fmt.Errorf("server certificate could not be read: %w", err)
			}
			now := time.Now()
			if now.Before(cert.NotBefore.Add(-24*time.Hour)) || now.After(cert.NotAfter) {
				return errors.New("server certificate is outside its validity dates")
			}
			sum := sha256.Sum256(raw[0])
			seen := hex.EncodeToString(sum[:])
			if observed != nil {
				observed.set(seen)
			}
			if fingerprint != "" && seen != fingerprint {
				return ErrFingerprintChanged
			}
			return nil
		},
	}
	transport := &http.Transport{
		TLSClientConfig:       config,
		DialContext:           (&net.Dialer{Timeout: 10 * time.Second}).DialContext,
		TLSHandshakeTimeout:   10 * time.Second,
		ResponseHeaderTimeout: 15 * time.Second,
		DisableKeepAlives:     true,
		Proxy:                 nil,
	}
	return &http.Client{Transport: transport, Timeout: timeout,
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
}

var ErrFingerprintChanged = errors.New("the server's certificate is not the one this device was paired with")

// APIError is a non-success answer from the server.
type APIError struct {
	Status int
	Code   string
}

func (e *APIError) Error() string { return fmt.Sprintf("server answered %d %s", e.Status, e.Code) }

// Identity is what a paired device needs to talk to its server.
type Identity struct {
	Address     string
	Fingerprint string
	DeviceID    string
	Key         ed25519.PrivateKey
}

func (id Identity) url(path string) string { return "https://" + id.Address + path }

func readJSON(response *http.Response, into any) error {
	defer response.Body.Close()
	data, err := io.ReadAll(io.LimitReader(response.Body, 64*1024))
	if err != nil {
		return err
	}
	if response.StatusCode < 200 || response.StatusCode > 299 {
		var failure struct {
			Error string `json:"error"`
		}
		_ = json.Unmarshal(data, &failure)
		return &APIError{Status: response.StatusCode, Code: failure.Error}
	}
	if into == nil {
		return nil
	}
	return json.Unmarshal(data, into)
}

type Hello struct {
	Product      string   `json:"product"`
	ProtocolMin  int      `json:"protocol_min"`
	ProtocolMax  int      `json:"protocol_max"`
	Capabilities []string `json:"capabilities"`
}

// Probe makes first contact: it reads the hello and returns the certificate fingerprint the server showed.
func Probe(ctx context.Context, address string) (Hello, string, error) {
	var observed Observed
	httpClient := NewHTTP("", &observed, 15*time.Second)
	request, _ := http.NewRequestWithContext(ctx, http.MethodGet, "https://"+address+"/v1/hello", nil)
	response, err := httpClient.Do(request)
	if err != nil {
		return Hello{}, "", err
	}
	var hello Hello
	if err := readJSON(response, &hello); err != nil {
		return Hello{}, "", err
	}
	if hello.Product != "snapchat-notify" {
		return Hello{}, "", errors.New("that address is not a Snapchat Notify server")
	}
	if hello.ProtocolMax < wire.ProtocolMin || hello.ProtocolMin > wire.ProtocolMax {
		return hello, observed.Get(), ErrProtocol
	}
	return hello, observed.Get(), nil
}

var ErrProtocol = errors.New("this app and the server speak different protocol versions; update the older one")

type PairInfo struct {
	Nickname, Hostname, OS, ClientVersion string
}

type PairResult struct {
	RequestID string
}

func post(ctx context.Context, httpClient *http.Client, url string, body any, into any) error {
	data, _ := json.Marshal(body)
	request, _ := http.NewRequestWithContext(ctx, http.MethodPost, url, bytes.NewReader(data))
	request.Header.Set("Content-Type", "application/json")
	response, err := httpClient.Do(request)
	if err != nil {
		return err
	}
	return readJSON(response, into)
}

// StartPairing sends the public key with a proof of the code. The code is never sent.
func StartPairing(ctx context.Context, address, fingerprint, code string, public string, info PairInfo) (string, error) {
	proof, err := wire.PairingProof(code, fingerprint, public)
	if err != nil {
		return "", err
	}
	httpClient := NewHTTP(fingerprint, nil, 20*time.Second)
	var answer struct {
		RequestID string `json:"request_id"`
	}
	err = post(ctx, httpClient, "https://"+address+"/v1/pair", map[string]any{
		"publicKey": public, "nickname": info.Nickname, "hostname": info.Hostname, "os": info.OS,
		"clientVersion": info.ClientVersion, "protocol_min": wire.ProtocolMin, "protocol_max": wire.ProtocolMax, "proof": proof,
	}, &answer)
	return answer.RequestID, err
}

type PairStatus struct {
	Status   string `json:"status"`
	DeviceID string `json:"device_id"`
	Protocol int    `json:"protocol"`
}

func CheckPairing(ctx context.Context, address, fingerprint, requestID string) (PairStatus, error) {
	var answer PairStatus
	err := post(ctx, NewHTTP(fingerprint, nil, 20*time.Second), "https://"+address+"/v1/pair/status", map[string]string{"request_id": requestID}, &answer)
	return answer, err
}

// WaitForApproval polls until the owner approves or denies, or the context ends.
func WaitForApproval(ctx context.Context, address, fingerprint, requestID string, every time.Duration) (PairStatus, error) {
	for {
		status, err := CheckPairing(ctx, address, fingerprint, requestID)
		if err != nil {
			var apiError *APIError
			if errors.As(err, &apiError) && apiError.Status == http.StatusNotFound {
				return PairStatus{Status: "expired"}, nil
			}
			if ctx.Err() != nil {
				return PairStatus{}, ctx.Err()
			}
		} else if status.Status != "pending" {
			return status, nil
		}
		select {
		case <-ctx.Done():
			return PairStatus{}, ctx.Err()
		case <-time.After(every):
		}
	}
}

func (id Identity) sign(request *http.Request, body []byte) error {
	nonce, err := wire.NewNonce()
	if err != nil {
		return err
	}
	now := strconv.FormatInt(time.Now().Unix(), 10)
	request.Header.Set("X-Device", id.DeviceID)
	request.Header.Set("X-Time", now)
	request.Header.Set("X-Nonce", nonce)
	request.Header.Set("X-Protocol-Min", strconv.Itoa(wire.ProtocolMin))
	request.Header.Set("X-Protocol-Max", strconv.Itoa(wire.ProtocolMax))
	request.Header.Set("X-Signature", wire.Sign(id.Key, request.Method, request.URL.RequestURI(), now, nonce, body, id.Fingerprint))
	return nil
}

func (id Identity) signed(ctx context.Context, method, path string, body []byte, timeout time.Duration) (*http.Response, error) {
	request, err := http.NewRequestWithContext(ctx, method, id.url(path), bytes.NewReader(body))
	if err != nil {
		return nil, err
	}
	if len(body) > 0 {
		request.Header.Set("Content-Type", "application/json")
	}
	if err := id.sign(request, body); err != nil {
		return nil, err
	}
	return NewHTTP(id.Fingerprint, nil, timeout).Do(request)
}

// CommandSummary is the only information about commands the server ever receives.
type CommandSummary struct {
	Label      string   `json:"label"`
	Enabled    bool     `json:"enabled"`
	EventTypes []string `json:"eventTypes"`
}

func (id Identity) ReportStatus(ctx context.Context, version, osName string, commands []CommandSummary) error {
	if commands == nil {
		commands = []CommandSummary{}
	}
	body, _ := json.Marshal(map[string]any{"clientVersion": version, "os": osName, "commands": commands})
	response, err := id.signed(ctx, http.MethodPost, "/v1/status", body, 20*time.Second)
	if err != nil {
		return err
	}
	return readJSON(response, nil)
}

type Summary struct {
	Runtime string `json:"runtime"`
	Watcher struct {
		State string `json:"state"`
	} `json:"watcher"`
	Targets []struct {
		ID      string `json:"id"`
		Enabled bool   `json:"enabled"`
		Label   string `json:"label"`
	} `json:"targets"`
	Forwarded []string `json:"forwarded"`
}

func (id Identity) Summary(ctx context.Context) (Summary, error) {
	response, err := id.signed(ctx, http.MethodGet, "/v1/summary", nil, 20*time.Second)
	if err != nil {
		return Summary{}, err
	}
	var summary Summary
	return summary, readJSON(response, &summary)
}

// Forget removes this device from the server. It is the only thing a client can delete, and only itself.
func (id Identity) Forget(ctx context.Context) error {
	response, err := id.signed(ctx, http.MethodDelete, "/v1/device", nil, 20*time.Second)
	if err != nil {
		return err
	}
	return readJSON(response, nil)
}
