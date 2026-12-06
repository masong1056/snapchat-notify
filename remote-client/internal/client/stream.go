package client

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"io"
	"math/rand"
	"net/http"
	"strings"
	"time"

	"github.com/masong1056/snapchat-notify/remote-client/internal/wire"
)

// State is what the app shows the person.
type State string

const (
	StateConnecting   State = "connecting"
	StateConnected    State = "connected"
	StateReconnecting State = "reconnecting"
	StateUnreachable  State = "unreachable"
	StateUpdateNeeded State = "update-needed"
	StateRemoved      State = "removed"
	StateRejected     State = "rejected"
	StateCertChanged  State = "certificate-changed"
)

type Listener struct {
	ID      Identity
	OnState func(State, string)
	OnEvent func(wire.Event)
	Backoff []time.Duration // delay steps; the last repeats
	Silence time.Duration   // reconnect when the server is silent this long (heartbeats arrive every 15 s)
	Jitter  bool
}

var defaultBackoff = []time.Duration{time.Second, 2 * time.Second, 5 * time.Second, 15 * time.Second, 30 * time.Second, 60 * time.Second}

// frame is one parsed Server-Sent Event.
type frame struct{ name, data string }

func readFrames(reader *bufio.Reader, out chan<- frame) error {
	var name string
	var data []string
	for {
		line, err := reader.ReadString('\n')
		if len(line) > 64*1024 {
			return errors.New("line too long")
		}
		line = strings.TrimRight(line, "\r\n")
		switch {
		case line == "":
			if name != "" || len(data) > 0 {
				out <- frame{name, strings.Join(data, "\n")}
			}
			name, data = "", nil
		case strings.HasPrefix(line, ":"):
			// comment/heartbeat: only proves the connection is alive
			out <- frame{name: ":"}
		case strings.HasPrefix(line, "event:"):
			name = strings.TrimSpace(line[6:])
		case strings.HasPrefix(line, "data:"):
			data = append(data, strings.TrimPrefix(strings.TrimPrefix(line, "data:"), " "))
		}
		if err != nil {
			return err
		}
	}
}

func (l *Listener) state(state State, detail string) {
	if l.OnState != nil {
		l.OnState(state, detail)
	}
}

// Run keeps one listening connection open until the context ends or the server removes this device.
func (l *Listener) Run(ctx context.Context) {
	backoff := l.Backoff
	if len(backoff) == 0 {
		backoff = defaultBackoff
	}
	silence := l.Silence
	if silence == 0 {
		silence = 45 * time.Second
	}
	attempt := 0
	l.state(StateConnecting, "")
	for ctx.Err() == nil {
		outcome := l.once(ctx, silence, &attempt)
		if outcome.stop || ctx.Err() != nil {
			return
		}
		step := attempt
		if step >= len(backoff) {
			step = len(backoff) - 1
		}
		delay := backoff[step]
		if outcome.slow && delay < 5*time.Minute {
			delay = 5 * time.Minute
		}
		if l.Jitter {
			delay += time.Duration(rand.Int63n(int64(delay)/4 + 1))
		}
		attempt++
		select {
		case <-ctx.Done():
			return
		case <-time.After(delay):
		}
	}
}

type outcome struct{ stop, slow bool }

func (l *Listener) once(ctx context.Context, silence time.Duration, attempt *int) outcome {
	runCtx, cancel := context.WithCancel(ctx)
	defer cancel()
	response, err := l.ID.signed(runCtx, http.MethodGet, "/v1/events", nil, 0)
	if err != nil {
		switch {
		case errors.Is(err, ErrFingerprintChanged) || strings.Contains(err.Error(), ErrFingerprintChanged.Error()):
			l.state(StateCertChanged, "The server's certificate changed. Pair this device again only if you trust the change.")
			return outcome{stop: true}
		case ctx.Err() == nil:
			l.state(StateUnreachable, "Cannot reach the server. Is Tailscale on, and is the server Mac awake?")
		}
		return outcome{}
	}
	if response.StatusCode != http.StatusOK {
		defer response.Body.Close()
		var failure struct {
			Error string `json:"error"`
		}
		data, _ := io.ReadAll(io.LimitReader(response.Body, 4096))
		_ = json.Unmarshal(data, &failure)
		switch {
		case response.StatusCode == http.StatusUnauthorized:
			l.state(StateRejected, "The server does not recognise this device. It may have been removed, or this computer's clock is wrong.")
			return outcome{slow: true}
		case response.StatusCode == http.StatusUpgradeRequired || failure.Error == "upgrade-required":
			l.state(StateUpdateNeeded, "Update Snapchat Notify Remote to keep working with this server.")
			return outcome{slow: true}
		case failure.Error == "server-update-required":
			l.state(StateUpdateNeeded, "The server is older than this app. Update Snapchat Notify on the server Mac.")
			return outcome{slow: true}
		}
		l.state(StateReconnecting, "The server answered with an error; trying again.")
		return outcome{}
	}
	defer response.Body.Close()
	frames := make(chan frame, 16)
	readErr := make(chan error, 1)
	go func() { readErr <- readFrames(bufio.NewReaderSize(response.Body, 16*1024), frames); close(frames) }()
	timer := time.NewTimer(silence)
	defer timer.Stop()
	for {
		select {
		case <-ctx.Done():
			return outcome{stop: true}
		case <-timer.C:
			l.state(StateReconnecting, "The server went quiet; reconnecting.")
			return outcome{}
		case item, ok := <-frames:
			if !ok {
				if ctx.Err() == nil {
					l.state(StateReconnecting, "Connection closed; reconnecting.")
				}
				return outcome{}
			}
			if !timer.Stop() {
				select {
				case <-timer.C:
				default:
				}
			}
			timer.Reset(silence)
			switch item.name {
			case "hello":
				*attempt = 0
				l.state(StateConnected, "")
			case "event":
				var event wire.Event
				if json.Unmarshal([]byte(item.data), &event) == nil && event.Validate() == nil && l.OnEvent != nil {
					l.OnEvent(event)
				}
			case "removed":
				l.state(StateRemoved, "The server owner removed this device. Pair again if you want to reconnect.")
				return outcome{stop: true}
			case "replaced":
				l.state(StateReconnecting, "Another copy of this device connected; this one stepped aside.")
				return outcome{slow: true}
			}
		}
	}
}
