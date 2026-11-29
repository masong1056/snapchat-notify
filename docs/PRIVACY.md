# Privacy and local data

## What is read and transmitted

The injected in-page hook reads notification title, body, tag and data and sends the title and body (each truncated to 512 characters), extracted UUID candidates and field shapes to the local watcher over Chrome DevTools Protocol on `127.0.0.1:9222`. The watcher inspects the body to classify event type; it uses the title for display-name fallback matching and, when explicitly enabled, name discovery. The app does not send this data to a remote service. Snapchat and Chrome still communicate with their own services. The debugging endpoint grants local processes powerful access to the signed-in profile: use only the dedicated `~/SnapChrome` profile on a trusted Mac and never expose or forward the port.

Normal event and history records do not include titles or bodies. Explicit, separately opted-in `watch --raw` can write titles and body previews to `helper/data/raw.jsonl`; it is sensitive. During contact discovery, non-target notifications do not enter normal event history or raw capture and cannot trigger automations. With discovery off, existing history and raw settings apply.

Shortcut input is off by default. When enabled for selected fields, the notification title is passed in memory to the configured local Shortcut and not added to event, trigger, or diagnostic records by this feature; notification body text is never included. Activity type and time continue to be recorded by the existing history settings. Separate raw capture and name discovery have their existing retention behavior, and the Shortcut may itself display or store its input.

Multiple watched people use the existing private configuration and history contact identifier fields. The trigger state stores keyed, pseudonymous per-person cooldown keys and their timing, not contact names or UUIDs; it remains private local data and should not be shared. Ambiguous matches do not trigger actions. Sanitized outputs do not include these keys.

## What stays on disk

In a legacy checkout these paths are under `helper/`; in a managed install they are under `~/Library/Application Support/SnapchatNotify/helper/`. The private config contains target identifiers and automation configuration. `data/history.sqlite` is mode 0600 and stores event type, time, target matching metadata and identifiers, plus health and trigger records; its default 30-day retention is configurable. Its WAL and shared-memory sidecars may exist. `data/events.jsonl` is append-only, defaults to recording all contacts' event metadata and is not governed by SQLite retention; it may contain identifiers. `data/agent-logs`, monitor and trigger state, ownership and lock files also remain locally. Do not share these files.

`data/contacts.sqlite` is mode 0600. It stores opaque handles, UUID candidates (or a local hash key for a legacy name-only target), user nicknames, observed titles and counts, first/last observation times, retention state, and event-time target labels keyed by event nonce. Older events are not retroactively labelled. Discovery is off by default; `data/contacts-discovery.json` stores its start and expiry. The latest discovery diagnostic contains only categories, booleans and outcomes, not values; stopping discovery removes it.

Unselected discoveries without nicknames expire after 14 days; retention runs approximately hourly and when contacts are listed. Selected and nicknamed entries remain until forgotten. **Forget** or **Forget all** removes the relevant contact, observations and event labels, not the configured target; discovery may observe them again. SQLite `secure_delete` and `VACUUM` reduce recoverable data in the live contacts database and its free pages, but cannot guarantee erasure from APFS snapshots, storage media, old raw logs, backups or exported copies. Inspect and separately remove copies when appropriate.

Migration, runtime updates and configuration changes retain private backups that can contain names and identifiers. Keep them private and remove only copies you no longer need after verifying recovery. SQLite snapshots and transferred configuration are sensitive too.

## Sharing and purging

Sanitized status, app copy-diagnostics and history exports exclude names, UUIDs, notification tags and bodies. Review paths and all output before sharing. Sanitized JSONL exports are not re-importable; the private original JSONL can be used for recovery. The optional legacy extension has separate privacy behavior described in the [reference](REFERENCE.md).

To purge an explicitly enabled raw capture, stop the watcher first and use `node helper/cli.js purge-raw` in the legacy checkout, or invoke the managed CLI with its `SNAP_HOME` set. This does not erase backups, snapshots or exports. Do not send raw logs, config, databases or contact names in a diagnostic report.
