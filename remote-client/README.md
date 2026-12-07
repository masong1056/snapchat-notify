# Snapchat Notify Remote: client core (Go)

This is the cross-platform engine of "Snapchat Notify Remote". It pairs with a Snapchat Notify server over your Tailscale network, listens for activity events, and runs commands **you** configured on this computer. It is listener-only and has no dependencies beyond the Go standard library.

Status: **preview, not released.** The macOS app ([`remote-app/`](../remote-app/README.md), a SwiftUI shell) wraps this core; **Windows and Linux: coming later (not available yet)**; no date is promised. Nothing here changes the Snapchat Notify app or its detection.

## What it does

* `discover`: checks that a server answers on a Tailscale address and shows its fingerprint (no pairing yet).
* `pair`: sends a one-time pairing code (the proof is bound to the server's certificate fingerprint, so a look-alike server fails) and waits for the owner to approve on the server Mac.
* `listen`: keeps a signed event stream open, reconnecting with backoff, and runs matching commands.
* `listen` also writes a small `state.json` (connection state only, no names or secrets) that the macOS app shows.
* `commands`: add, list, enable, disable, remove, or test commands. Each command is bound to a person label and event types.
* `forget`: tells the server to forget this device, then deletes the device key and server settings (commands are kept).

## Safety rules (enforced in code, covered by tests)

* The server never sends command text. Only your own configured commands run.
* Pinned certificate: the SHA-256 of the server certificate must match what you compared at pairing time. A changed certificate stops everything (`certificate-changed`) until you pair again.
* Pairing needs the person to type the short fingerprint seen on the server (at least 12 hex characters), and the server owner to approve.
* Events must be fresh (within 2 minutes) and each id is used once, so a replay does not run anything twice.
* Commands run without a shell unless you chose `shell` mode, with a fixed small environment (`PATH`, `HOME`, `SNAP_EVENT_TYPE`, `SNAP_OBSERVED_AT`, `SNAP_TARGET`, optionally `SNAP_TARGET_NAME`), a timeout (default 30 s, whole process group killed), a cooldown, and limits of 1 at a time per command and 5 in total. Files that other users can write to are refused (macOS/Linux).
* The activity log records only times, command labels, and outcomes, never paths, arguments, or output. It is a 0600 file rotated at 512 KB.
* No telemetry.

## Honest limits

* On macOS the device key is stored in your login Keychain (item `com.snapchat-notify.remote.device-key`, not synced to iCloud). An older install's `device.key` file is moved into the Keychain the first time any command runs: the key is saved, read back and compared, and only then is the file overwritten and deleted. If the Keychain can't be used, an existing key file keeps working and a notice is printed to stderr; a new key is never created behind your back and the key is never regenerated. `forget` removes the Keychain item and any file. On other systems the key stays in a `0600` file in the config folder. Set `SNAPCHAT_NOTIFY_REMOTE_KEY_STORE=file` to choose the file on purpose (headless machines, tests).
* Only tested against the Snapchat Notify Node gateway on loopback (a real gateway process, not a mock) and against local test servers. A real Tailscale network, Windows and Linux machines, and live Snapchat events are **not** tested.

## Build and test

```sh
go test ./...
```

```sh
go build -ldflags "-X github.com/masong1056/snapchat-notify/remote-client/internal/app.Version=1.3.0" -o snapchat-notify-remote ./cmd/snapchat-notify-remote
```

The live test starts the helper in `../helper` (needs Node; set `NODE=/path/to/node` to pick one) and skips itself if Node is not found. Cross-compile check:

```sh
GOOS=windows go vet ./... && GOOS=linux go vet ./...
```

## Certificate spike (Swift)

`spikes/run-swift-pin-check.sh` starts the real Node gateway on loopback and checks that Apple's TLS stack (URLSession plus Security, TLS 1.3) accepts the hand-built certificate when pinned by SHA-256, and refuses a wrong pin. Set `ARCH=x86_64` (and `NODE=/usr/local/bin/node`) to run it under Rosetta.
