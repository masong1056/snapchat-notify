package runner

import (
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/masong1056/snapchat-notify/remote-client/internal/wire"
)

func sampleEvent() wire.Event {
	return wire.Event{V: 1, Type: "event", ID: "11111111-1111-4111-8111-111111111111", Event: "chat", ObservedAt: "2026-01-01T00:00:00Z",
		SentAt: "2026-01-01T00:00:00Z", Target: strings.Repeat("a", 32), TargetName: "Friend"}
}

type recorder struct {
	mu   sync.Mutex
	list []Outcome
}

func (r *recorder) add(outcome Outcome) { r.mu.Lock(); r.list = append(r.list, outcome); r.mu.Unlock() }
func (r *recorder) results(command string) []string {
	r.mu.Lock()
	defer r.mu.Unlock()
	var out []string
	for _, item := range r.list {
		if item.CommandID == command {
			out = append(out, item.Result)
		}
	}
	return out
}

func script(t *testing.T, body string, mode os.FileMode) string {
	path := filepath.Join(t.TempDir(), "run.sh")
	if err := os.WriteFile(path, []byte("#!/bin/sh\n"+body+"\n"), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(path, mode); err != nil {
		t.Fatal(err)
	}
	return path
}

func TestValidateRejectsUnsafeCommands(t *testing.T) {
	good := Command{ID: "a", Label: "x", EventTypes: []string{"chat"}, Mode: ModeExec, Path: "/bin/echo"}
	if err := good.Validate("darwin"); err != nil {
		t.Fatal(err)
	}
	cases := map[string]func(*Command){
		"relative path": func(c *Command) { c.Path = "echo" },
		"no events":     func(c *Command) { c.EventTypes = nil },
		"bad event":     func(c *Command) { c.EventTypes = []string{"typing"} },
		"no label":      func(c *Command) { c.Label = " " },
		"bad mode":      func(c *Command) { c.Mode = "powershell" },
		"empty shell":   func(c *Command) { c.Mode = ModeShell; c.ShellLine = "" },
		"bad target":    func(c *Command) { c.Target = "abc" },
		"long timeout":  func(c *Command) { c.TimeoutSec = 9999 },
	}
	for name, mutate := range cases {
		bad := good
		mutate(&bad)
		if bad.Validate("darwin") == nil {
			t.Errorf("%s should be rejected", name)
		}
	}
	shortcut := Command{ID: "s", Label: "x", EventTypes: []string{"chat"}, Mode: ModeShortcut, Shortcut: "Hi"}
	if shortcut.Validate("linux") == nil || shortcut.Validate("darwin") != nil {
		t.Error("Shortcuts must be macOS only")
	}
	shell := Command{ID: "s", Label: "x", EventTypes: []string{"chat"}, Mode: ModeShell, ShellLine: "true"}
	if shell.Validate("windows") == nil {
		t.Error("shell mode must be refused on Windows")
	}
}

func TestMatching(t *testing.T) {
	event := sampleEvent()
	base := Command{Enabled: true, EventTypes: []string{"chat", "snap"}}
	if !base.Matches(event) {
		t.Fatal("should match")
	}
	off := base
	off.Enabled = false
	other := base
	other.Target = strings.Repeat("b", 32)
	snapOnly := base
	snapOnly.EventTypes = []string{"snap"}
	same := base
	same.Target = event.Target
	if off.Matches(event) || other.Matches(event) || snapOnly.Matches(event) || !same.Matches(event) {
		t.Fatal("matching rules are wrong")
	}
}

func TestEnvironmentIsFixedAndMinimal(t *testing.T) {
	t.Setenv("SECRET_TOKEN", "do-not-pass")
	env := strings.Join(Environment(sampleEvent()), "\n")
	for _, want := range []string{"SNAP_EVENT_TYPE=chat", "SNAP_TARGET=" + strings.Repeat("a", 32), "SNAP_TARGET_NAME=Friend", "SNAP_OBSERVED_AT=2026-01-01T00:00:00Z"} {
		if !strings.Contains(env, want) {
			t.Errorf("missing %s", want)
		}
	}
	if strings.Contains(env, "SECRET_TOKEN") {
		t.Error("the client's own environment must not leak into commands")
	}
}

func TestRunsWithoutAShellSoNoValueIsInterpreted(t *testing.T) {
	out := filepath.Join(t.TempDir(), "out.txt")
	path := script(t, `printf '%s|%s' "$1" "$SNAP_TARGET_NAME" > "$2"`, 0o700)
	var rec recorder
	run := New("darwin", rec.add)
	event := sampleEvent()
	event.TargetName = "$(touch /tmp/pwned); `id`"
	run.Handle([]Command{{ID: "c", Label: "x", Enabled: true, EventTypes: []string{"chat"}, Mode: ModeExec, Path: path, Args: []string{"a;b $HOME", out}}}, event)
	run.Wait()
	data, _ := os.ReadFile(out)
	if string(data) != "a;b $HOME|$(touch /tmp/pwned); `id`" {
		t.Fatalf("values were interpreted: %q", data)
	}
	if got := rec.results("c"); len(got) != 2 || got[1] != "ok" {
		t.Fatalf("results %v", got)
	}
}

func TestRefusesWritableAndMissingPrograms(t *testing.T) {
	var rec recorder
	run := New("darwin", rec.add)
	command := Command{ID: "w", Label: "x", Enabled: true, EventTypes: []string{"chat"}, Mode: ModeExec, Path: script(t, "true", 0o722)}
	missing := Command{ID: "m", Label: "x", Enabled: true, EventTypes: []string{"chat"}, Mode: ModeExec, Path: "/nonexistent/program"}
	notExec := Command{ID: "n", Label: "x", Enabled: true, EventTypes: []string{"chat"}, Mode: ModeExec, Path: script(t, "true", 0o600)}
	run.Handle([]Command{command, missing, notExec}, sampleEvent())
	run.Wait()
	for _, id := range []string{"w", "m", "n"} {
		if got := rec.results(id); len(got) != 1 || got[0] != "skipped" {
			t.Errorf("%s: %v", id, got)
		}
	}
}

func TestTimeoutKillsTheWholeProcessGroup(t *testing.T) {
	marker := filepath.Join(t.TempDir(), "child-alive")
	path := script(t, `(sleep 2; touch "$1") & sleep 30`, 0o700)
	var rec recorder
	run := New("darwin", rec.add)
	started := time.Now()
	run.Handle([]Command{{ID: "t", Label: "x", Enabled: true, EventTypes: []string{"chat"}, Mode: ModeExec, Path: path, Args: []string{marker}, TimeoutSec: 1}}, sampleEvent())
	run.Wait()
	if time.Since(started) > 5*time.Second {
		t.Fatal("did not stop at the timeout")
	}
	time.Sleep(2500 * time.Millisecond)
	if _, err := os.Stat(marker); err == nil {
		t.Fatal("a child process survived the timeout")
	}
	if got := rec.results("t"); got[len(got)-1] != "timeout" {
		t.Fatalf("results %v", got)
	}
}

func TestCooldownAndOneAtATime(t *testing.T) {
	var rec recorder
	run := New("darwin", rec.add)
	slow := script(t, "sleep 1", 0o700)
	command := Command{ID: "s", Label: "x", Enabled: true, EventTypes: []string{"chat"}, Mode: ModeExec, Path: slow}
	run.Handle([]Command{command}, sampleEvent())
	run.Handle([]Command{command}, sampleEvent())
	run.Wait()
	if got := rec.results("s"); len(got) != 3 || count(got, "skipped") != 1 || count(got, "ok") != 1 {
		t.Fatalf("a second run must wait for the first: %v", got)
	}
	cooled := Command{ID: "k", Label: "x", Enabled: true, EventTypes: []string{"chat"}, Mode: ModeShell, ShellLine: "true", CooldownSec: 60}
	run.Handle([]Command{cooled}, sampleEvent())
	run.Wait()
	run.Handle([]Command{cooled}, sampleEvent())
	run.Wait()
	if got := rec.results("k"); len(got) != 3 || count(got, "skipped") != 1 || count(got, "ok") != 1 {
		t.Fatalf("cooldown: %v", got)
	}
}

func count(list []string, value string) int {
	total := 0
	for _, item := range list {
		if item == value {
			total++
		}
	}
	return total
}

func TestTotalLimit(t *testing.T) {
	var rec recorder
	run := New("darwin", rec.add)
	var commands []Command
	for _, id := range []string{"1", "2", "3", "4", "5", "6", "7"} {
		commands = append(commands, Command{ID: id, Label: "x", Enabled: true, EventTypes: []string{"chat"}, Mode: ModeShell, ShellLine: "sleep 1"})
	}
	run.Handle(commands, sampleEvent())
	run.Wait()
	skipped := 0
	for _, command := range commands {
		for _, result := range rec.results(command.ID) {
			if result == "skipped" {
				skipped++
			}
		}
	}
	if skipped != 2 {
		t.Fatalf("expected 2 skipped past the limit of %d, got %d", MaxTotal, skipped)
	}
}

func TestActivityLogRecordsNoOutputOrPaths(t *testing.T) {
	file := filepath.Join(t.TempDir(), "activity.jsonl")
	log := &ActivityLog{Path: file}
	run := New("darwin", log.Write)
	run.Handle([]Command{{ID: "c", Label: "Visible label", Enabled: true, EventTypes: []string{"chat"}, Mode: ModeShell, ShellLine: "echo secret-output /private/path"}}, sampleEvent())
	run.Wait()
	data, _ := os.ReadFile(file)
	text := string(data)
	if !strings.Contains(text, "Visible label") || strings.Contains(text, "secret-output") || strings.Contains(text, "/private/path") {
		t.Fatalf("activity log content is wrong: %s", text)
	}
	if info, _ := os.Stat(file); info.Mode().Perm() != 0o600 {
		t.Error("the activity log must be private")
	}
}
