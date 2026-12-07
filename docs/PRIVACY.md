# Privacy and local data

What the app reads, what it stores and for how long, and how to remove it. The [README](../README.md#privacy-and-security) has the short version; this page has the detail. Related: [user guide](USER-GUIDE.md), [troubleshooting](TROUBLESHOOTING.md), [technical reference](REFERENCE.md). There is **no telemetry**: the app adds no analytics, tracking or crash reporting and has no server. The one connection the app makes by itself is the update check described below. Chrome and Snapchat still talk to their own services as they normally do.

## Update checks

The app contains the Sparkle updater. With automatic checks on (the default; turn them off in Settings ▸ Updates) it periodically requests `appcast.xml` from this project's GitHub Releases. That is an ordinary web request to GitHub, so GitHub and your network can see your IP address and standard request headers, which include the app and Sparkle versions. The app does not send a system profile (`SUSendProfileInfo` is off) and sends no names, settings or Snapchat activity. It never installs an update without asking. An update archive is accepted only if its EdDSA signature matches the public key in the app. The exact headers were not captured in testing, so they are described from Sparkle's documented behaviour. Installing an update replaces the app only; the monitoring runtime and your data are untouched.

## What is read and transmitted

The injected in-page hook reads notification title, body, tag and data and sends the title and body (each truncated to 512 characters), extracted UUID candidates and field shapes to the local watcher over Chrome DevTools Protocol on `127.0.0.1:9222`. The watcher inspects the body to classify event type; it uses the title for display-name fallback matching and, when finding people is on, name discovery. The app does not send this data to a remote service.

Normal event and history records do not include titles or bodies. A raw capture mode exists only in the command-line tool (`watch --raw`); the app never turns it on, and it can write titles and body previews to `helper/data/raw.jsonl`, which is sensitive. During contact discovery, non-target notifications do not enter normal event history or raw capture and cannot trigger automations. With discovery off, existing history and raw settings apply.

Shortcut input is off by default. When enabled for selected fields, the notification title is passed in memory to the configured local Shortcut (or, for a script action that opts in, as the `SNAP_SENDER` environment variable) and not added to event, trigger, or diagnostic records by this feature; notification body text is never included. Activity type and time continue to be recorded by the existing history settings. Separate raw capture and name discovery have their existing retention behavior, and the Shortcut may itself display or store its input.

Multiple watched people use the existing private configuration and history contact identifier fields. The trigger state stores keyed, pseudonymous per-person cooldown keys and their timing, not contact names or UUIDs; it remains private local data and should not be shared. Ambiguous matches do not trigger actions. Sanitized outputs do not include these keys.

## What stays on disk

In a legacy checkout these paths are under `helper/`; in a managed install (the normal case with the app) they are under `~/Library/Application Support/SnapchatNotify/helper/`, next to the private Chrome profile in `chrome-profile/`. The private config contains target identifiers and automation configuration, and is written readable only by your user when you apply settings. `data/history.sqlite` is mode 0600 and stores event type, time, target matching metadata and identifiers, plus health and trigger records; its default 30-day retention is configurable. Its WAL and shared-memory sidecars may exist. `data/events.jsonl` is append-only, defaults to recording all contacts' event metadata and is not governed by SQLite retention; it may contain identifiers. `data/agent-logs`, monitor and trigger state, ownership and lock files also remain locally. Do not share these files.

`data/contacts.sqlite` is mode 0600. It stores opaque handles, UUID candidates (or a local hash key for a legacy name-only target), user nicknames, observed titles and counts, first/last observation times, retention state, and event-time target labels keyed by event nonce. Older events are not retroactively labelled. Discovery is off by default; `data/contacts-discovery.json` stores its start and expiry. The latest discovery diagnostic contains only categories, booleans and outcomes, not values; stopping discovery removes it.

Unselected discoveries without nicknames expire after 14 days; retention runs approximately hourly and when contacts are listed. Selected and nicknamed entries remain until forgotten. **Forget** or **Forget all** removes the relevant contact, observations and event labels, not the configured target; discovery may observe them again. SQLite `secure_delete` and `VACUUM` reduce recoverable data in the live contacts database and its free pages, but cannot guarantee erasure from APFS snapshots, storage media, old raw logs, backups or exported copies. Inspect and separately remove copies when appropriate.

Migration, runtime updates and configuration changes retain private backups that can contain names and identifiers. Keep them private and remove only copies you no longer need after verifying recovery. SQLite snapshots and transferred configuration are sensitive too.

## Items outside the app folder

Besides its own folder, the app leaves a few things elsewhere; the README's [Where files live](../README.md#where-files-live) table is the maintained list (the two LaunchAgent files, the app's preferences, short-lived temporary files, Chrome and macOS caches, and an optional settings export you choose to save). The location and contents of Chrome and system caches have not been audited. **Remove Snapchat Notify data** deletes the app's own folder, its two LaunchAgents and its preferences, and leaves the rest, including any older setup and `~/SnapChrome`. Removing the private Chrome profile signs you out of Snapchat in that browser. Backups and snapshots made by your own tools are not touched.

## Remote gateway (optional, off by default)

If you turn on the Remote preview (command line only in this phase), a separate local process shares a minimal copy of each qualifying event with devices **you** paired over your own Tailscale network: a random event id, the activity type, the time, an opaque per-install target id and, if you gave that person a nickname on the People page, that nickname (never the Snapchat name). It never shares the Snapchat name, the person's identifier, message text or any command, and it never listens on the public internet. Its files (device public keys, a self-signed certificate and key, a one-time pairing code while pairing) live in `data/remote/` with owner-only permissions; nothing is logged that could pair or sign in. Turning Remote off, or forgetting a device, takes effect within seconds. On the device side, Snapchat Notify Remote stores its private signing key in your macOS login Keychain on that Mac (not synced to iCloud, never sent anywhere). It can be read by your logged-in user and by backups of that keychain; Forget removes it. A key file from an earlier version is moved into the Keychain, then overwritten and deleted. Details: [`REMOTE.md`](REMOTE.md).

## Security posture

- **Debugging port.** The private Chrome exposes Chrome's debugging interface on `127.0.0.1:9222`, reachable only from this Mac. Any program running as your user can use it to control that browser profile, including its Snapchat session. This is an accepted risk; use the app only on a Mac you trust and never expose or forward the port. The helper rejects a browser WebSocket host other than loopback.
- **Permissions.** The app does not ask you to grant broad macOS permissions (for example Full Disk Access or Accessibility). If macOS shows an unexpected notice, do not grant broad access to dismiss it; see [troubleshooting](TROUBLESHOOTING.md).
- **Signing.** The app is ad-hoc signed without the hardened runtime and is not notarized. The build downloads a pinned Node release and checks its SHA-256.
- **Ownership checks.** The app refuses to act on LaunchAgent files or folders whose ownership it cannot verify, and fails closed when it cannot classify an existing installation.
- **Configuration file.** Applying settings writes the file readable only by your user and keeps one private backup.
- **Scripts.** Script actions are chosen and set up on this Mac only; no remote device or Snapchat content can supply a script, a path or a command line. The helper runs a script directly (no shell, no arguments) with a fixed small environment, and refuses to run one that others can change. Paths are never logged, reviewed in text or exported. A script runs with your own permissions and can do anything you can, so only use scripts you trust.
- **Shortcut names.** The helper passes the name after `--` so a name starting with a dash cannot be read as an option. This is a helper change and reaches an existing install only through a [runtime update](USER-GUIDE.md#7-updating).
- **Command-line errors.** Errors from the command-line tool do not include local paths (also a helper change).
- **Not done.** Opening log files without following symbolic links was considered and not adopted. Raw capture logs (command-line only) have no automatic expiry. Same-user access to the debugging port is not prevented.

## Sharing and purging

Sanitized status, app copy-diagnostics and history exports exclude names, UUIDs, notification tags and bodies. Review paths and all output before sharing. Sanitized JSONL exports are not re-importable; the private original JSONL can be used for recovery. The optional legacy extension has separate privacy behavior described in the [reference](REFERENCE.md).

To purge an explicitly enabled raw capture, stop the watcher first and use `node helper/cli.js purge-raw` in the legacy checkout, or invoke the managed CLI with its `SNAP_HOME` set. This does not erase backups, snapshots or exports. Do not send raw logs, config, databases or contact names in a diagnostic report.
