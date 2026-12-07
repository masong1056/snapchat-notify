// snapchat-notify-remote is the listener core of Snapchat Notify Remote. The macOS app wraps it; it is
// also usable directly from a terminal.
package main

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"os/signal"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"github.com/masong1056/snapchat-notify/remote-client/internal/app"
	"github.com/masong1056/snapchat-notify/remote-client/internal/client"
	"github.com/masong1056/snapchat-notify/remote-client/internal/runner"
)

const usage = `Snapchat Notify Remote (listener)

  snapchat-notify-remote [--dir FOLDER] <command>

  discover <host:port>                 show the server's certificate fingerprint
  pair --server host:port --code ABCD-2345 --fingerprint "xxxx xxxx xxxx xxxx xxxx xxxx" [--name NAME]
  status [--json]                      this device and the server's view of it
  listen [--json]                      stay connected and run your commands
  commands list [--json]
  commands add --label NAME --events chat,snap,calling,missed_call (--path FILE [--arg X ...] | --shell LINE | --shortcut NAME)
               [--target ID] [--timeout SECONDS] [--cooldown SECONDS] [--disabled]
  commands enable|disable|remove|test <id>
  forget                               remove this device from the server and erase its key
  version
`

type multi []string

func (m *multi) String() string     { return strings.Join(*m, " ") }
func (m *multi) Set(v string) error { *m = append(*m, v); return nil }

func defaultDir() string {
	base, err := os.UserConfigDir()
	if err != nil {
		base = os.TempDir()
	}
	return filepath.Join(base, "SnapchatNotifyRemote")
}

func main() {
	os.Exit(run(os.Args[1:], os.Stdout, os.Stderr))
}

func run(args []string, stdout, stderr io.Writer) int {
	global := flag.NewFlagSet("snapchat-notify-remote", flag.ContinueOnError)
	global.SetOutput(io.Discard)
	dir := global.String("dir", defaultDir(), "")
	if err := global.Parse(args); err != nil || global.NArg() == 0 {
		fmt.Fprint(stderr, usage)
		return 2
	}
	rest := global.Args()
	a := app.NewForDevice(*dir, func(message string) { fmt.Fprintln(stderr, "Notice:", message) })
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	if err := dispatch(ctx, a, rest[0], rest[1:], stdout); err != nil {
		fmt.Fprintln(stderr, "Error:", err)
		return 1
	}
	return 0
}

func printJSON(out io.Writer, value any) {
	data, _ := json.Marshal(value)
	fmt.Fprintln(out, string(data))
}

func dispatch(ctx context.Context, a *app.App, command string, args []string, out io.Writer) error {
	switch command {
	case "version":
		fmt.Fprintln(out, app.Version)
	case "discover":
		if len(args) != 1 {
			return errors.New("usage: discover host:port")
		}
		fingerprint, err := a.Discover(ctx, args[0])
		if err != nil {
			return err
		}
		fmt.Fprintln(out, "Server fingerprint:", shortOf(fingerprint))
	case "pair":
		return pair(ctx, a, args, out)
	case "status":
		return status(ctx, a, args, out)
	case "listen":
		return listen(ctx, a, args, out)
	case "commands":
		return commands(a, args, out)
	case "forget":
		if err := a.Forget(ctx); err != nil {
			return err
		}
		fmt.Fprintln(out, "This device was removed from the server and its key was erased.")
	default:
		return fmt.Errorf("unknown command %q\n\n%s", command, usage)
	}
	return nil
}

func shortOf(fingerprint string) string {
	parts := make([]string, 0, 6)
	for i := 0; i+4 <= 24 && i+4 <= len(fingerprint); i += 4 {
		parts = append(parts, fingerprint[i:i+4])
	}
	return strings.Join(parts, " ")
}

func pair(ctx context.Context, a *app.App, args []string, out io.Writer) error {
	set := flag.NewFlagSet("pair", flag.ContinueOnError)
	server := set.String("server", "", "")
	code := set.String("code", "", "")
	fingerprint := set.String("fingerprint", "", "")
	name := set.String("name", "", "")
	if err := set.Parse(args); err != nil || *server == "" || *code == "" || *fingerprint == "" {
		return errors.New("usage: pair --server host:port --code ABCD-2345 --fingerprint \"xxxx xxxx xxxx xxxx xxxx xxxx\"\n(the fingerprint is shown on the server's screen; this check is what protects you from a fake server)")
	}
	ctx, cancel := context.WithTimeout(ctx, 6*time.Minute)
	defer cancel()
	err := a.Pair(ctx, app.PairRequest{Address: *server, Code: *code, ExpectedShort: *fingerprint, Nickname: *name,
		OnWaiting: func(string) { fmt.Fprintln(out, "Waiting for the server owner to approve this device...") }})
	if err != nil {
		return err
	}
	fmt.Fprintln(out, "Paired. Run `snapchat-notify-remote listen` to start listening.")
	return nil
}

func status(ctx context.Context, a *app.App, args []string, out io.Writer) error {
	set := flag.NewFlagSet("status", flag.ContinueOnError)
	asJSON := set.Bool("json", false, "")
	if err := set.Parse(args); err != nil {
		return err
	}
	config, err := a.Store.Load()
	if err != nil {
		return err
	}
	result := map[string]any{"paired": config.Server != nil, "commands": len(config.Commands), "version": app.Version}
	if config.Server != nil {
		result["server"] = config.Server.Address
		result["serverFingerprint"] = shortOf(config.Server.Fingerprint)
		result["nickname"] = config.Server.Nickname
		reach, cancel := context.WithTimeout(ctx, 10*time.Second)
		summary, err := a.Summary(reach)
		cancel()
		if err != nil {
			result["reachable"] = false
			result["problem"] = err.Error()
		} else {
			result["reachable"] = true
			result["watcher"] = summary.Watcher.State
			result["forwarded"] = summary.Forwarded
			// Only the label you chose on the server and an opaque id; never a Snapchat name.
			people := []map[string]any{}
			for _, target := range summary.Targets {
				people = append(people, map[string]any{"id": target.ID, "label": target.Label, "enabled": target.Enabled})
			}
			result["people"] = people
		}
	}
	if *asJSON {
		printJSON(out, result)
		return nil
	}
	if config.Server == nil {
		fmt.Fprintln(out, "Not paired with a server.")
		return nil
	}
	fmt.Fprintf(out, "Server: %s (fingerprint %s)\n", result["server"], result["serverFingerprint"])
	if result["reachable"] == true {
		fmt.Fprintf(out, "Reachable: yes. Server watcher: %v. Forwarded events: %v\n", result["watcher"], result["forwarded"])
	} else {
		fmt.Fprintf(out, "Reachable: no (%v)\n", result["problem"])
	}
	fmt.Fprintf(out, "Commands: %d\n", len(config.Commands))
	return nil
}

func listen(ctx context.Context, a *app.App, args []string, out io.Writer) error {
	set := flag.NewFlagSet("listen", flag.ContinueOnError)
	asJSON := set.Bool("json", false, "")
	if err := set.Parse(args); err != nil {
		return err
	}
	return a.Listen(ctx, func(state client.State, detail string) {
		if *asJSON {
			printJSON(out, map[string]string{"state": string(state), "detail": detail})
			return
		}
		if detail != "" {
			fmt.Fprintf(out, "%s: %s\n", state, detail)
		} else {
			fmt.Fprintln(out, state)
		}
	})
}

func newID() string {
	raw := make([]byte, 4)
	_, _ = rand.Read(raw)
	return hex.EncodeToString(raw)
}

func commands(a *app.App, args []string, out io.Writer) error {
	if len(args) == 0 {
		return errors.New("usage: commands list|add|enable|disable|remove|test")
	}
	config, err := a.Store.Load()
	if err != nil {
		return err
	}
	find := func(id string) int {
		for index, command := range config.Commands {
			if command.ID == id {
				return index
			}
		}
		return -1
	}
	switch args[0] {
	case "list":
		set := flag.NewFlagSet("list", flag.ContinueOnError)
		asJSON := set.Bool("json", false, "")
		if err := set.Parse(args[1:]); err != nil {
			return err
		}
		if *asJSON {
			printJSON(out, config.Commands)
			return nil
		}
		if len(config.Commands) == 0 {
			fmt.Fprintln(out, "No commands yet.")
		}
		for _, command := range config.Commands {
			state := "off"
			if command.Enabled {
				state = "on"
			}
			fmt.Fprintf(out, "%s  %s  [%s]  %s  %s\n", command.ID, command.Label, state, strings.Join(command.EventTypes, ","), command.Mode)
		}
	case "add":
		set := flag.NewFlagSet("add", flag.ContinueOnError)
		var arguments multi
		label := set.String("label", "", "")
		events := set.String("events", "", "")
		path := set.String("path", "", "")
		shell := set.String("shell", "", "")
		shortcut := set.String("shortcut", "", "")
		target := set.String("target", "", "")
		timeout := set.Int("timeout", 0, "")
		cooldown := set.Int("cooldown", 0, "")
		disabled := set.Bool("disabled", false, "")
		set.Var(&arguments, "arg", "")
		if err := set.Parse(args[1:]); err != nil {
			return err
		}
		command := runner.Command{ID: newID(), Label: *label, Enabled: !*disabled, EventTypes: strings.Split(*events, ","), Target: *target,
			TimeoutSec: *timeout, CooldownSec: *cooldown}
		switch {
		case *path != "" && *shell == "" && *shortcut == "":
			command.Mode, command.Path, command.Args = runner.ModeExec, *path, arguments
		case *shell != "" && *path == "" && *shortcut == "":
			command.Mode, command.ShellLine = runner.ModeShell, *shell
		case *shortcut != "" && *path == "" && *shell == "":
			command.Mode, command.Shortcut = runner.ModeShortcut, *shortcut
		default:
			return errors.New("choose exactly one of --path, --shell or --shortcut")
		}
		if err := command.Validate(a.Goos); err != nil {
			return err
		}
		if command.Mode == runner.ModeExec {
			if err := runner.CheckFile(command.Path); err != nil {
				return err
			}
		}
		config.Commands = append(config.Commands, command)
		if err := a.Store.Save(config); err != nil {
			return err
		}
		fmt.Fprintln(out, "Added", command.ID)
	case "enable", "disable", "remove", "test":
		if len(args) != 2 {
			return fmt.Errorf("usage: commands %s <id>", args[0])
		}
		index := find(args[1])
		if index < 0 {
			return errors.New("no command with that id")
		}
		switch args[0] {
		case "test":
			return a.Test(args[1])
		case "remove":
			config.Commands = append(config.Commands[:index], config.Commands[index+1:]...)
		default:
			config.Commands[index].Enabled = args[0] == "enable"
		}
		if err := a.Store.Save(config); err != nil {
			return err
		}
		fmt.Fprintln(out, "Done.")
	default:
		return errors.New("usage: commands list|add|enable|disable|remove|test")
	}
	return nil
}
