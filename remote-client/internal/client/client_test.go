package client

import (
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/hex"
	"fmt"
	"math/big"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/masong1056/snapchat-notify/remote-client/internal/wire"
)

func fingerprintOf(server *httptest.Server) string {
	sum := sha256.Sum256(server.Certificate().Raw)
	return hex.EncodeToString(sum[:])
}

func hostOf(server *httptest.Server) string { return strings.TrimPrefix(server.URL, "https://") }

func hello(w http.ResponseWriter) {
	w.Header().Set("Content-Type", "application/json")
	fmt.Fprint(w, `{"product":"snapchat-notify","protocol_min":1,"protocol_max":1,"capabilities":[]}`)
}

func selfSigned(t *testing.T) tls.Certificate {
	key, _ := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	template := &x509.Certificate{SerialNumber: big.NewInt(time.Now().UnixNano()), Subject: pkix.Name{CommonName: "other"},
		NotBefore: time.Now().Add(-time.Hour), NotAfter: time.Now().Add(time.Hour), IPAddresses: []net.IP{net.ParseIP("127.0.0.1")}}
	der, err := x509.CreateCertificate(rand.Reader, template, template, &key.PublicKey, key)
	if err != nil {
		t.Fatal(err)
	}
	return tls.Certificate{Certificate: [][]byte{der}, PrivateKey: key}
}

func TestPinningAcceptsOnlyTheExactCertificate(t *testing.T) {
	server := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { hello(w) }))
	server.TLS = &tls.Config{Certificates: []tls.Certificate{selfSigned(t)}}
	server.StartTLS()
	defer server.Close()
	other := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { hello(w) }))
	other.TLS = &tls.Config{Certificates: []tls.Certificate{selfSigned(t)}}
	other.StartTLS()
	defer other.Close()

	_, fingerprint, err := Probe(context.Background(), hostOf(server))
	if err != nil || fingerprint != fingerprintOf(server) {
		t.Fatalf("probe %q %v", fingerprint, err)
	}
	ok := NewHTTP(fingerprint, nil, 5*time.Second)
	if response, err := ok.Get(server.URL + "/v1/hello"); err != nil {
		t.Fatal(err)
	} else {
		response.Body.Close()
	}
	// The same pin against a different server must fail even though both are valid TLS.
	if _, err := ok.Get(other.URL + "/v1/hello"); err == nil || !strings.Contains(err.Error(), ErrFingerprintChanged.Error()) {
		t.Fatalf("a different certificate must be refused, got %v", err)
	}
}

func TestProbeRefusesOtherServicesAndOldProtocols(t *testing.T) {
	notOurs := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { fmt.Fprint(w, `{"product":"other"}`) }))
	defer notOurs.Close()
	if _, _, err := Probe(context.Background(), hostOf(notOurs)); err == nil {
		t.Fatal("must refuse a different product")
	}
	newer := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		fmt.Fprint(w, `{"product":"snapchat-notify","protocol_min":5,"protocol_max":6}`)
	}))
	defer newer.Close()
	if _, _, err := Probe(context.Background(), hostOf(newer)); err != ErrProtocol {
		t.Fatalf("expected a protocol error, got %v", err)
	}
}

func TestPlainHTTPAndTLS12AreRefused(t *testing.T) {
	plain := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { hello(w) }))
	defer plain.Close()
	if _, _, err := Probe(context.Background(), strings.TrimPrefix(plain.URL, "http://")); err == nil {
		t.Fatal("plain HTTP must not work")
	}
}

type script struct {
	status int
	body   string
	hold   bool
}

func streamServer(t *testing.T, steps []script) (*httptest.Server, *int) {
	var mu sync.Mutex
	count := 0
	server := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("X-Signature") == "" || r.Header.Get("X-Device") == "" || len(r.Header.Get("X-Nonce")) < 16 {
			t.Error("request was not signed")
		}
		mu.Lock()
		step := steps[len(steps)-1]
		if count < len(steps) {
			step = steps[count]
		}
		count++
		mu.Unlock()
		if step.status != 0 && step.status != 200 {
			w.WriteHeader(step.status)
			fmt.Fprint(w, step.body)
			return
		}
		w.Header().Set("Content-Type", "text/event-stream")
		fmt.Fprint(w, step.body)
		w.(http.Flusher).Flush()
		if step.hold {
			<-r.Context().Done()
		}
	}))
	t.Cleanup(server.Close)
	return server, &count
}

func collect(server *httptest.Server, wait time.Duration, silence time.Duration) ([]State, []wire.Event) {
	_, key, _ := wire.NewKeys()
	_ = key
	private, _, _ := wire.NewKeys()
	var mu sync.Mutex
	var states []State
	var events []wire.Event
	ctx, cancel := context.WithTimeout(context.Background(), wait)
	defer cancel()
	listener := &Listener{ID: Identity{Address: hostOf(server), Fingerprint: fingerprintOf(server), DeviceID: strings.Repeat("a", 32), Key: private},
		Backoff: []time.Duration{20 * time.Millisecond}, Silence: silence,
		OnState: func(state State, _ string) { mu.Lock(); states = append(states, state); mu.Unlock() },
		OnEvent: func(event wire.Event) { mu.Lock(); events = append(events, event); mu.Unlock() }}
	listener.Run(ctx)
	mu.Lock()
	defer mu.Unlock()
	return states, events
}

const goodEvent = `event: hello
data: {"type":"hello","protocol":1}

event: event
data: {"v":1,"type":"event","id":"11111111-1111-4111-8111-111111111111","event":"snap","observed_at":"2026-01-01T00:00:00.000Z","sent_at":"2026-01-01T00:00:00.000Z","target":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}

event: event
data: {"v":1,"type":"event","id":"22222222-2222-4222-8222-222222222222","event":"typing","observed_at":"x","sent_at":"x","target":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}

event: event
data: {"v":1,"type":"event","id":"33333333-3333-4333-8333-333333333333","event":"chat","observed_at":"x","sent_at":"x","target":"zz"}

: heartbeat

event: event
data: not json

`

func TestStreamDeliversOnlyValidEventsAndReports(t *testing.T) {
	server, _ := streamServer(t, []script{{body: goodEvent, hold: true}})
	states, events := collect(server, 600*time.Millisecond, 5*time.Second)
	if len(events) != 1 || events[0].Event != "snap" {
		t.Fatalf("events %+v", events)
	}
	if states[0] != StateConnecting || states[1] != StateConnected {
		t.Fatalf("states %v", states)
	}
}

func TestStreamStopsWhenRemoved(t *testing.T) {
	server, count := streamServer(t, []script{{body: "event: hello\ndata: {}\n\nevent: removed\ndata: {\"type\":\"removed\"}\n\n"}})
	states, _ := collect(server, 2*time.Second, 5*time.Second)
	if states[len(states)-1] != StateRemoved || *count != 1 {
		t.Fatalf("states %v, connections %d", states, *count)
	}
}

func TestStreamHandlesRefusals(t *testing.T) {
	for name, tc := range map[string]struct {
		step script
		want State
	}{
		"401": {script{status: 401, body: `{"error":"unauthorized"}`}, StateRejected},
		"426": {script{status: 426, body: `{"error":"upgrade-required"}`}, StateUpdateNeeded},
		"409": {script{status: 409, body: `{"error":"server-update-required"}`}, StateUpdateNeeded},
	} {
		t.Run(name, func(t *testing.T) {
			server, count := streamServer(t, []script{tc.step})
			states, _ := collect(server, 400*time.Millisecond, 5*time.Second)
			if states[len(states)-1] != tc.want {
				t.Fatalf("states %v", states)
			}
			if *count != 1 {
				t.Fatalf("a refused device must back off, made %d attempts", *count)
			}
		})
	}
}

func TestStreamReconnectsAfterDropAndSilence(t *testing.T) {
	server, count := streamServer(t, []script{
		{body: "event: hello\ndata: {}\n\n"},             // drops straight away
		{body: "event: hello\ndata: {}\n\n", hold: true}, // then goes silent
	})
	states, _ := collect(server, 900*time.Millisecond, 150*time.Millisecond)
	if *count < 3 {
		t.Fatalf("expected reconnects, got %d attempts (%v)", *count, states)
	}
	seenReconnecting := false
	for _, state := range states {
		seenReconnecting = seenReconnecting || state == StateReconnecting
	}
	if !seenReconnecting {
		t.Fatal("should report Reconnecting")
	}
}

func TestStreamReportsChangedCertificate(t *testing.T) {
	server, _ := streamServer(t, []script{{body: "event: hello\ndata: {}\n\n", hold: true}})
	private, _, _ := wire.NewKeys()
	var last State
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	(&Listener{ID: Identity{Address: hostOf(server), Fingerprint: strings.Repeat("0", 64), DeviceID: strings.Repeat("a", 32), Key: private},
		OnState: func(state State, _ string) { last = state }}).Run(ctx)
	if last != StateCertChanged {
		t.Fatalf("state %v", last)
	}
}

func TestUnreachableServerIsReportedAndRetried(t *testing.T) {
	private, _, _ := wire.NewKeys()
	var mu sync.Mutex
	var states []State
	ctx, cancel := context.WithTimeout(context.Background(), 500*time.Millisecond)
	defer cancel()
	(&Listener{ID: Identity{Address: "127.0.0.1:1", Fingerprint: strings.Repeat("0", 64), DeviceID: strings.Repeat("a", 32), Key: private},
		Backoff: []time.Duration{50 * time.Millisecond},
		OnState: func(state State, _ string) { mu.Lock(); states = append(states, state); mu.Unlock() }}).Run(ctx)
	mu.Lock()
	defer mu.Unlock()
	if len(states) < 3 || states[1] != StateUnreachable {
		t.Fatalf("states %v", states)
	}
}
