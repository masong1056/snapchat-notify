// Package app joins the pieces: pairing, listening and running commands.
package app

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"time"

	"github.com/masong1056/snapchat-notify/remote-client/internal/client"
	"github.com/masong1056/snapchat-notify/remote-client/internal/runner"
	"github.com/masong1056/snapchat-notify/remote-client/internal/store"
	"github.com/masong1056/snapchat-notify/remote-client/internal/wire"
)

// Version is set at build time.
var Version = "0.0.0-dev"

type App struct {
	Store *store.Store
	Goos  string
}

// New keeps the device key in a private file inside dir (used by tests and other systems).
func New(dir string) *App { return &App{Store: &store.Store{Dir: dir}, Goos: runtime.GOOS} }

// NewForDevice is what the real command uses: on macOS the device key lives in the Keychain, and notices (such as a
// key that could not be moved yet) go to warn.
func NewForDevice(dir string, warn func(string)) *App {
	a := New(dir)
	a.Store.Vault = store.DefaultVault(dir)
	a.Store.Warn = warn
	return a
}

func (a *App) identity() (client.Identity, store.Config, error) {
	config, err := a.Store.Load()
	if err != nil {
		return client.Identity{}, config, err
	}
	if config.Server == nil {
		return client.Identity{}, config, errors.New("this device is not paired with a server yet")
	}
	key, err := a.Store.Key()
	if err != nil {
		return client.Identity{}, config, err
	}
	return client.Identity{Address: config.Server.Address, Fingerprint: config.Server.Fingerprint, DeviceID: config.Server.DeviceID, Key: key}, config, nil
}

// Discover makes first contact and returns the server's certificate fingerprint for the person to compare.
func (a *App) Discover(ctx context.Context, address string) (string, error) {
	_, fingerprint, err := client.Probe(ctx, address)
	return fingerprint, err
}

type PairRequest struct {
	Address       string
	Code          string
	ExpectedShort string // what the person read on the server's screen; required
	Nickname      string
	Poll          time.Duration
	OnWaiting     func(requestID string)
}

// Pair proves the code, waits for the owner to approve, then saves the server and key.
func (a *App) Pair(ctx context.Context, request PairRequest) error {
	if !wire.ValidCode(request.Code) {
		return errors.New("the code should be 8 letters and numbers, like ABCD-2345")
	}
	config, err := a.Store.Load()
	if err != nil {
		return err
	}
	if config.Server != nil {
		return errors.New("this device is already paired; forget the server first to pair with another")
	}
	_, fingerprint, err := client.Probe(ctx, request.Address)
	if err != nil {
		return err
	}
	expected := strings.ToLower(strings.NewReplacer(" ", "", ":", "").Replace(request.ExpectedShort))
	if len(expected) < 12 || !strings.HasPrefix(fingerprint, expected) {
		return fmt.Errorf("the server's fingerprint is %s, which does not match what you entered; do not continue unless it matches the server's screen", wire.ShortFingerprint(fingerprint))
	}
	key, err := a.Store.EnsureKey()
	if err != nil {
		return err
	}
	hostname, _ := os.Hostname()
	nickname := request.Nickname
	if nickname == "" {
		nickname = hostname
	}
	requestID, err := client.StartPairing(ctx, request.Address, fingerprint, request.Code, wire.PublicKeyOf(key), client.PairInfo{
		Nickname: nickname, Hostname: hostname, OS: a.Goos, ClientVersion: Version})
	if err != nil {
		var apiError *client.APIError
		if errors.As(err, &apiError) && apiError.Status == 401 {
			return errors.New("the code was not accepted (wrong, expired or used up); ask for a new one")
		}
		return err
	}
	if request.OnWaiting != nil {
		request.OnWaiting(requestID)
	}
	poll := request.Poll
	if poll == 0 {
		poll = 2 * time.Second
	}
	result, err := client.WaitForApproval(ctx, request.Address, fingerprint, requestID, poll)
	if err != nil {
		return err
	}
	switch result.Status {
	case "approved":
	case "denied":
		return errors.New("the server owner denied this device")
	default:
		return errors.New("the request expired before the owner approved it; start again with a new code")
	}
	config.Server = &store.Server{Address: request.Address, Fingerprint: fingerprint, DeviceID: result.DeviceID, Nickname: nickname}
	return a.Store.Save(config)
}

func summaries(commands []runner.Command) []client.CommandSummary {
	out := make([]client.CommandSummary, 0, len(commands))
	for _, command := range commands {
		out = append(out, client.CommandSummary{Label: command.Label, Enabled: command.Enabled, EventTypes: command.EventTypes})
	}
	return out
}

// ReportCommands tells the server only command names, on/off and event types.
func (a *App) ReportCommands(ctx context.Context) error {
	id, config, err := a.identity()
	if err != nil {
		return err
	}
	return id.ReportStatus(ctx, Version, a.Goos, summaries(config.Commands))
}

func (a *App) Summary(ctx context.Context) (client.Summary, error) {
	id, _, err := a.identity()
	if err != nil {
		return client.Summary{}, err
	}
	return id.Summary(ctx)
}

// Forget tells the server (best effort) and erases the local pairing and key. Commands are kept.
func (a *App) Forget(ctx context.Context) error {
	id, config, err := a.identity()
	if err != nil {
		return err
	}
	informed := id.Forget(ctx) == nil
	config.Server = nil
	if err := a.Store.Save(config); err != nil {
		return err
	}
	if err := a.Store.DeleteKey(); err != nil {
		return err
	}
	if !informed {
		return errors.New("forgotten on this computer, but the server could not be reached; remove this device on the server too")
	}
	return nil
}

// Listen runs until the context ends. onState receives status changes.
func (a *App) Listen(ctx context.Context, onState func(client.State, string)) error {
	id, _, err := a.identity()
	if err != nil {
		return err
	}
	seen := store.NewSeen()
	activity := &runner.ActivityLog{Path: filepath.Join(a.Store.Dir, "activity.jsonl")}
	run := runner.New(a.Goos, activity.Write)
	defer a.Store.WriteListenerState("stopped", "")
	listener := &client.Listener{ID: id, Jitter: true, OnState: func(state client.State, detail string) {
		a.Store.WriteListenerState(string(state), detail)
		if onState != nil {
			onState(state, detail)
		}
		if state == client.StateConnected {
			go func() { _ = a.ReportCommands(ctx) }()
		}
	}, OnEvent: func(event wire.Event) {
		if !seen.Fresh(event) {
			return
		}
		config, err := a.Store.Load()
		if err != nil {
			return
		}
		run.Handle(config.Commands, event)
	}}
	listener.Run(ctx)
	run.Wait()
	return nil
}

// Test runs one command as if a fresh event had arrived, so the person can check it works.
func (a *App) Test(commandID string) error {
	config, err := a.Store.Load()
	if err != nil {
		return err
	}
	for _, command := range config.Commands {
		if command.ID != commandID {
			continue
		}
		if err := command.Validate(a.Goos); err != nil {
			return err
		}
		command.Enabled, command.CooldownSec, command.Target = true, 0, ""
		activity := &runner.ActivityLog{Path: filepath.Join(a.Store.Dir, "activity.jsonl")}
		run := runner.New(a.Goos, activity.Write)
		now := time.Now().UTC().Format(time.RFC3339Nano)
		run.Handle([]runner.Command{command}, wire.Event{V: 1, Type: "event", ID: "00000000-0000-4000-8000-000000000000",
			Event: command.EventTypes[0], ObservedAt: now, SentAt: now, Target: strings.Repeat("0", 32)})
		run.Wait()
		return nil
	}
	return errors.New("no command with that id")
}
