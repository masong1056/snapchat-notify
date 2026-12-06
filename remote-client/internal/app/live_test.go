package app

import (
	"bytes"
	"context"
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
	"time"

	"github.com/masong1056/snapchat-notify/remote-client/internal/client"
	"github.com/masong1056/snapchat-notify/remote-client/internal/runner"
)

// This test drives the REAL Node gateway on loopback. It is the proof that the hand-built certificate,
// the pairing proof and the request signatures are accepted by the Go client.
// Set NODE to choose the Node binary (for example the Intel one under Rosetta); the test is skipped if Node is missing.

type server struct {
	t    *testing.T
	home string
	node string
	root string
	port int
	env  []string
}

func startServer(t *testing.T) *server {
	t.Helper()
	node := os.Getenv("NODE")
	if node == "" {
		found, err := exec.LookPath("node")
		if err != nil {
			t.Skip("node is not installed; the live gateway test is skipped")
		}
		node = found
	}
	root, _ := filepath.Abs("../../..")
	home, err := os.MkdirTemp("", "snrc")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(home) })
	listener, _ := net.Listen("tcp", "127.0.0.1:0")
	port := listener.Addr().(*net.TCPAddr).Port
	listener.Close()
	s := &server{t: t, home: home, node: node, root: root, port: port,
		env: append(os.Environ(), "SNAP_HOME="+home, "SNAP_REMOTE_TEST_BIND=127.0.0.1")}
	s.cli("enable", "--port", fmt.Sprint(port))
	serve := exec.Command(node, filepath.Join(root, "helper", "cli.js"), "remote", "serve")
	serve.Env = s.env
	var output bytes.Buffer
	serve.Stdout, serve.Stderr = &output, &output
	if err := serve.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = serve.Process.Kill(); _, _ = serve.Process.Wait() })
	deadline := time.Now().Add(15 * time.Second)
	for !strings.Contains(s.cli("status"), "Gateway: listening") {
		if time.Now().After(deadline) {
			t.Fatalf("gateway did not start: %s", output.String())
		}
		time.Sleep(150 * time.Millisecond)
	}
	return s
}

func (s *server) cli(args ...string) string {
	cmd := exec.Command(s.node, append([]string{filepath.Join(s.root, "helper", "cli.js"), "remote"}, args...)...)
	cmd.Env = s.env
	out, err := cmd.CombinedOutput()
	if err != nil {
		s.t.Fatalf("remote %v: %v\n%s", args, err, out)
	}
	return string(out)
}

func (s *server) inject(id, event, target string) {
	cmd := exec.Command(s.node, filepath.Join(s.root, "remote-client", "testdata", "inject.js"), s.home, id, event, target)
	cmd.Env = s.env
	if out, err := cmd.CombinedOutput(); err != nil {
		s.t.Fatalf("inject: %v %s", err, out)
	}
}

func (s *server) address() string { return fmt.Sprintf("127.0.0.1:%d", s.port) }

func waitFor(t *testing.T, what string, limit time.Duration, ok func() bool) {
	t.Helper()
	deadline := time.Now().Add(limit)
	for !ok() {
		if time.Now().After(deadline) {
			t.Fatalf("timed out waiting for %s", what)
		}
		time.Sleep(50 * time.Millisecond)
	}
}

func TestLiveGateway(t *testing.T) {
	s := startServer(t)
	ctx, cancel := context.WithTimeout(context.Background(), 90*time.Second)
	defer cancel()
	device := New(t.TempDir())

	pairText := s.cli("pair-start")
	code := regexp.MustCompile(`Pairing code: ([A-Z0-9]{4}-[A-Z0-9]{4})`).FindStringSubmatch(pairText)[1]
	short := regexp.MustCompile(`Server fingerprint: ([0-9a-f ]+)`).FindStringSubmatch(pairText)[1]

	// A wrong fingerprint typed by the person must stop pairing before the code is used.
	err := device.Pair(ctx, PairRequest{Address: s.address(), Code: code, ExpectedShort: "0000 0000 0000 0000 0000 0000"})
	if err == nil || !strings.Contains(err.Error(), "does not match") {
		t.Fatalf("expected a fingerprint mismatch, got %v", err)
	}
	// A wrong code is refused, and the server counts the try.
	err = device.Pair(ctx, PairRequest{Address: s.address(), Code: "AAAA-AAAA", ExpectedShort: short})
	if err == nil || !strings.Contains(err.Error(), "code was not accepted") {
		t.Fatalf("expected a wrong-code message, got %v", err)
	}

	paired := make(chan error, 1)
	go func() {
		paired <- device.Pair(ctx, PairRequest{Address: s.address(), Code: code, ExpectedShort: short, Nickname: "Test client", Poll: 150 * time.Millisecond})
	}()
	var requestID string
	waitFor(t, "the pending request", 20*time.Second, func() bool {
		match := regexp.MustCompile(`(?m)^([0-9a-f]{8})  Test client`).FindStringSubmatch(s.cli("pending"))
		if match != nil {
			requestID = match[1]
		}
		return match != nil
	})
	s.cli("approve", requestID)
	if err := <-paired; err != nil {
		t.Fatal(err)
	}
	config, _ := device.Store.Load()
	if config.Server == nil || len(config.Server.DeviceID) != 32 {
		t.Fatal("pairing was not saved")
	}
	if !strings.Contains(s.cli("devices"), "Test client") {
		t.Fatal("server does not list the device")
	}

	// A command that writes the environment it was given, so we can see exactly what a command receives.
	out := filepath.Join(t.TempDir(), "env.txt")
	script := filepath.Join(t.TempDir(), "hook.sh")
	if err := os.WriteFile(script, []byte("#!/bin/sh\nenv | sort > \"$1\"\n"), 0o700); err != nil {
		t.Fatal(err)
	}
	config.Commands = []runner.Command{{ID: "c1", Label: "Write env", Enabled: true, EventTypes: []string{"chat", "snap"}, Mode: runner.ModeExec, Path: script, Args: []string{out}}}
	if err := device.Store.Save(config); err != nil {
		t.Fatal(err)
	}

	listenCtx, stop := context.WithCancel(ctx)
	states := make(chan client.State, 32)
	done := make(chan struct{})
	go func() {
		_ = device.Listen(listenCtx, func(state client.State, _ string) { states <- state })
		close(done)
	}()
	waitFor(t, "connected", 20*time.Second, func() bool {
		for {
			select {
			case state := <-states:
				if state == client.StateConnected {
					return true
				}
			default:
				return false
			}
		}
	})

	target := strings.Repeat("ab", 16)
	s.inject("11111111-1111-4111-8111-111111111111", "snap", target)
	waitFor(t, "the command to run", 10*time.Second, func() bool { _, err := os.Stat(out); return err == nil })
	waitFor(t, "env file content", 5*time.Second, func() bool { data, _ := os.ReadFile(out); return bytes.Contains(data, []byte("SNAP_TARGET=")) })
	data, _ := os.ReadFile(out)
	for _, want := range []string{"SNAP_EVENT_TYPE=snap", "SNAP_TARGET=" + target, "SNAP_OBSERVED_AT="} {
		if !bytes.Contains(data, []byte(want)) {
			t.Errorf("environment is missing %s:\n%s", want, data)
		}
	}
	if bytes.Contains(data, []byte("SNAP_HOME")) {
		t.Error("the command must not inherit the client's environment")
	}

	// The server only learns labels, flags and event types.
	waitFor(t, "the command summary on the server", 15*time.Second, func() bool {
		data, _ := os.ReadFile(filepath.Join(s.home, "data", "remote", "seen.json"))
		return strings.Contains(string(data), "Write env")
	})
	seenData, _ := os.ReadFile(filepath.Join(s.home, "data", "remote", "seen.json"))
	if strings.Contains(string(seenData), script) || strings.Contains(string(seenData), out) {
		t.Error("the server must never learn paths or arguments")
	}

	// Removing the device on the server stops the listener and tells the person why.
	removed := make(chan struct{}, 1)
	go func() {
		for state := range states {
			if state == client.StateRemoved {
				removed <- struct{}{}
				return
			}
		}
	}()
	deviceLine := regexp.MustCompile(`(?m)^([0-9a-f]{8})\b.*Test client`).FindStringSubmatch(s.cli("devices"))
	if deviceLine == nil {
		t.Fatal("cannot find the device id")
	}
	s.cli("forget", deviceLine[1])
	select {
	case <-removed:
	case <-time.After(10 * time.Second):
		t.Fatal("the client was not told it was removed")
	}
	stop()
	<-done
}
