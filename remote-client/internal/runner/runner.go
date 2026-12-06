// Package runner runs the commands the person configured on this computer when an event arrives.
// Nothing the server sends is ever placed in a command line: only fixed, validated values go into the
// environment.
package runner

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"time"

	"github.com/masong1056/snapchat-notify/remote-client/internal/wire"
)

const (
	ModeExec     = "exec"     // absolute executable plus arguments, no shell
	ModeShell    = "shell"    // /bin/sh -c "<line>", opt-in
	ModeShortcut = "shortcut" // macOS only: /usr/bin/shortcuts run -- <name>

	MaxPerCommand = 1
	MaxTotal      = 5
)

type Command struct {
	ID          string   `json:"id"`
	Label       string   `json:"label"`
	Enabled     bool     `json:"enabled"`
	EventTypes  []string `json:"eventTypes"`
	Target      string   `json:"target,omitempty"` // empty means any target
	Mode        string   `json:"mode"`
	Path        string   `json:"path,omitempty"`
	Args        []string `json:"args,omitempty"`
	ShellLine   string   `json:"shellLine,omitempty"`
	Shortcut    string   `json:"shortcut,omitempty"`
	TimeoutSec  int      `json:"timeoutSec,omitempty"`
	CooldownSec int      `json:"cooldownSec,omitempty"`
}

// Validate checks a command before it is saved or run. goos is runtime.GOOS in production.
func (c Command) Validate(goos string) error {
	if strings.TrimSpace(c.Label) == "" || len(c.Label) > 64 || strings.ContainsAny(c.Label, "\x00\r\n") {
		return errors.New("give the command a short name (up to 64 characters)")
	}
	if len(c.EventTypes) == 0 {
		return errors.New("choose at least one event type")
	}
	for _, kind := range c.EventTypes {
		ok := false
		for _, known := range wire.Forwardable {
			ok = ok || known == kind
		}
		if !ok {
			return fmt.Errorf("unknown event type %q", kind)
		}
	}
	if c.Target != "" && len(c.Target) != 32 {
		return errors.New("target must be a 32-character id from the server")
	}
	if c.TimeoutSec < 0 || c.TimeoutSec > 600 || c.CooldownSec < 0 || c.CooldownSec > 86400 {
		return errors.New("timeout must be 0-600 seconds and cooldown 0-86400 seconds")
	}
	switch c.Mode {
	case ModeExec:
		if !filepath.IsAbs(c.Path) {
			return errors.New("use the full path to the program, starting with /")
		}
		if strings.ContainsAny(c.Path, "\x00") {
			return errors.New("invalid path")
		}
		for _, arg := range c.Args {
			if strings.ContainsRune(arg, 0) {
				return errors.New("invalid argument")
			}
		}
	case ModeShell:
		if goos == "windows" {
			return errors.New("shell mode is not available on Windows")
		}
		if strings.TrimSpace(c.ShellLine) == "" || strings.ContainsRune(c.ShellLine, 0) {
			return errors.New("enter the shell line to run")
		}
	case ModeShortcut:
		if goos != "darwin" {
			return errors.New("Shortcuts only exist on macOS")
		}
		if strings.TrimSpace(c.Shortcut) == "" || len(c.Shortcut) > 200 || strings.ContainsRune(c.Shortcut, 0) {
			return errors.New("enter the Shortcut's name")
		}
	default:
		return errors.New("mode must be exec, shell or shortcut")
	}
	return nil
}

// CheckFile refuses a program that another user could have replaced.
func CheckFile(path string) error {
	info, err := os.Stat(path)
	if err != nil {
		return fmt.Errorf("cannot find %s", path)
	}
	if !info.Mode().IsRegular() {
		return fmt.Errorf("%s is not a file", path)
	}
	if runtime.GOOS == "windows" {
		return nil // Windows has no permission bits; the Windows client will check ACLs
	}
	if info.Mode().Perm()&0o111 == 0 {
		return fmt.Errorf("%s is not an executable file", path)
	}
	if info.Mode().Perm()&0o022 != 0 {
		return fmt.Errorf("%s can be changed by other users (group or world writable); fix its permissions first", path)
	}
	return nil
}

type Outcome struct {
	Time      time.Time `json:"time"`
	Command   string    `json:"command"`
	CommandID string    `json:"commandId"`
	Event     string    `json:"event"`
	Result    string    `json:"result"` // started, ok, failed, timeout, skipped
	ExitCode  int       `json:"exitCode,omitempty"`
	Reason    string    `json:"reason,omitempty"`
}

type Runner struct {
	Goos           string
	Log            func(Outcome)
	Now            func() time.Time
	DefaultTimeout time.Duration

	mu        sync.Mutex
	running   map[string]int
	total     int
	last      map[string]time.Time
	wg        sync.WaitGroup
	shell     string
	shortcuts string
}

func New(goos string, log func(Outcome)) *Runner {
	return &Runner{Goos: goos, Log: log, Now: time.Now, DefaultTimeout: 30 * time.Second,
		running: map[string]int{}, last: map[string]time.Time{}, shell: "/bin/sh", shortcuts: "/usr/bin/shortcuts"}
}

// Wait blocks until started commands finish (used by tests and on shutdown).
func (r *Runner) Wait() { r.wg.Wait() }

func (r *Runner) note(outcome Outcome) {
	if r.Log != nil {
		r.Log(outcome)
	}
}

// Matches reports whether the command wants this event.
func (c Command) Matches(event wire.Event) bool {
	if !c.Enabled {
		return false
	}
	if c.Target != "" && c.Target != event.Target {
		return false
	}
	for _, kind := range c.EventTypes {
		if kind == event.Event {
			return true
		}
	}
	return false
}

// Handle starts every matching command without waiting for it. It never returns an error to the caller:
// problems are recorded in the activity log.
func (r *Runner) Handle(commands []Command, event wire.Event) {
	for _, command := range commands {
		if !command.Matches(event) {
			continue
		}
		r.start(command, event)
	}
}

func (r *Runner) skip(command Command, event wire.Event, reason string) {
	r.note(Outcome{Time: r.Now(), Command: command.Label, CommandID: command.ID, Event: event.Event, Result: "skipped", Reason: reason})
}

func (r *Runner) start(command Command, event wire.Event) {
	if err := command.Validate(r.Goos); err != nil {
		r.skip(command, event, err.Error())
		return
	}
	argv, err := r.argv(command)
	if err != nil {
		r.skip(command, event, err.Error())
		return
	}
	r.mu.Lock()
	now := r.Now()
	switch {
	case r.running[command.ID] >= MaxPerCommand:
		r.mu.Unlock()
		r.skip(command, event, "the previous run is still going")
		return
	case r.total >= MaxTotal:
		r.mu.Unlock()
		r.skip(command, event, "too many commands running at once")
		return
	case command.CooldownSec > 0 && now.Sub(r.last[command.ID]) < time.Duration(command.CooldownSec)*time.Second:
		r.mu.Unlock()
		r.skip(command, event, "cooldown")
		return
	}
	r.running[command.ID]++
	r.total++
	r.last[command.ID] = now
	r.wg.Add(1)
	r.mu.Unlock()
	go r.execute(command, event, argv)
}

func (r *Runner) argv(command Command) ([]string, error) {
	switch command.Mode {
	case ModeExec:
		if err := CheckFile(command.Path); err != nil {
			return nil, err
		}
		return append([]string{command.Path}, command.Args...), nil
	case ModeShell:
		return []string{r.shell, "-c", command.ShellLine}, nil
	default:
		return []string{r.shortcuts, "run", "--", command.Shortcut}, nil
	}
}

// Environment is fixed. Only values that were validated as identifiers, an event name or a time are included;
// the owner-typed target label is passed only when it is plain text without control characters.
func Environment(event wire.Event) []string {
	env := []string{
		"PATH=/usr/bin:/bin:/usr/sbin:/sbin",
		"SNAP_EVENT_TYPE=" + event.Event,
		"SNAP_OBSERVED_AT=" + event.ObservedAt,
		"SNAP_TARGET=" + event.Target,
	}
	if home := os.Getenv("HOME"); home != "" {
		env = append(env, "HOME="+home)
	}
	if event.TargetName != "" {
		env = append(env, "SNAP_TARGET_NAME="+event.TargetName)
	}
	return env
}

func (r *Runner) execute(command Command, event wire.Event, argv []string) {
	defer r.wg.Done()
	defer func() { r.mu.Lock(); r.running[command.ID]--; r.total--; r.mu.Unlock() }()
	timeout := r.DefaultTimeout
	if command.TimeoutSec > 0 {
		timeout = time.Duration(command.TimeoutSec) * time.Second
	}
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	cmd := exec.Command(argv[0], argv[1:]...)
	cmd.Env = Environment(event)
	cmd.Stdin, cmd.Stdout, cmd.Stderr = nil, nil, nil
	cmd.SysProcAttr = processGroup()
	r.note(Outcome{Time: r.Now(), Command: command.Label, CommandID: command.ID, Event: event.Event, Result: "started"})
	if err := cmd.Start(); err != nil {
		r.note(Outcome{Time: r.Now(), Command: command.Label, CommandID: command.ID, Event: event.Event, Result: "failed", Reason: "could not start"})
		return
	}
	done := make(chan error, 1)
	go func() { done <- cmd.Wait() }()
	select {
	case err := <-done:
		code := 0
		result := "ok"
		var exit *exec.ExitError
		if errors.As(err, &exit) {
			code, result = exit.ExitCode(), "failed"
		} else if err != nil {
			result = "failed"
		}
		r.note(Outcome{Time: r.Now(), Command: command.Label, CommandID: command.ID, Event: event.Event, Result: result, ExitCode: code})
	case <-ctx.Done():
		killGroup(cmd)
		<-done
		r.note(Outcome{Time: r.Now(), Command: command.Label, CommandID: command.ID, Event: event.Event, Result: "timeout", Reason: "stopped after the time limit"})
	}
}

// ActivityLog appends outcomes to a JSON-lines file. It never records output, paths or arguments.
type ActivityLog struct {
	mu   sync.Mutex
	Path string
	Max  int64
}

func (a *ActivityLog) Write(outcome Outcome) {
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.Max == 0 {
		a.Max = 512 * 1024
	}
	if info, err := os.Stat(a.Path); err == nil && info.Size() > a.Max {
		_ = os.Rename(a.Path, a.Path+".1")
	}
	file, err := os.OpenFile(a.Path, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o600)
	if err != nil {
		return
	}
	defer file.Close()
	line, _ := json.Marshal(outcome)
	_, _ = file.Write(append(line, '\n'))
}
