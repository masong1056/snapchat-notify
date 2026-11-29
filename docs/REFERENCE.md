# Technical and legacy reference

For current installation, privacy and transfer guidance, start with the [README](../README.md). This detailed reference retains the watcher and optional legacy extension instructions. Its checkout CLI commands describe the legacy layout; an already-managed installation uses its managed runtime and explicit in-app runtime updates instead.

## Native app reference

The macOS 15+ app is an interface to the existing checkout and its two LaunchAgents. It reads state and history directly, without Node, so it can still show available information when the watcher is down. Contact controls use the installed backend. Closing the app leaves monitoring running. Select the existing checkout on first launch; nothing is copied or migrated. The chat-list extension is optional and is not needed by the app.

**Air — build** from the repository root with Xcode installed:

```sh
sh app/build-app.sh
```

This builds an arm64/x86_64 app, ad-hoc signs it, verifies it, and creates `app/build/Snapchat Notify.zip`. AirDrop the ZIP to the Pro.

The build downloads the pinned Node.js 24.22.3 LTS macOS arm64 and x64 archives from nodejs.org on first use, compares their SHA-256 values with the official checksum list **and** the pinned values in `app/runtime-node.json`, and caches them under `~/Library/Caches/SnapchatNotify/`. This verifies hashes, not the Node release team's cryptographic signature. No binaries are committed. The app includes the Node license, source archive hashes, and a per-file runtime hash manifest. Its ad-hoc signature does not enable hardened runtime, which would require an appropriate JIT entitlement.

**Pro — install:** double-click the ZIP in Downloads, then move `Snapchat Notify.app` to Applications. The app is ad-hoc signed, not notarized; a free Apple Developer account is sufficient and no account or certificate is needed for this build. If macOS blocks first launch, use Finder's right-click **Open**, and follow the macOS confirmation if offered. If needed, inspect the downloaded app and remove its quarantine attribute only after trusting the transferred build:

```sh
xattr -dr com.apple.quarantine "/Applications/Snapchat Notify.app"
```

**Pro — update the existing checkout** before using settings (the app's validator requires the updated backend):

```sh
git pull --ff-only
```

Run this in the existing Pro checkout. Open the app and choose that folder (the one containing `helper/cli.js`). Its menu-bar item opens the dashboard; quit the app without stopping the watcher.

### Simple and Advanced views

The app opens in **Simple** mode by default, including for existing installations. The always-visible interface switch selects **Advanced** for History, Diagnostics, migration and runtime update controls, discovery diagnostics, and detailed automation and alert settings. Simple shows the overall monitor state, target name, latest activity and Shortcut result, monitoring controls, contacts, and basic Shortcut and event settings. Contacts links to the existing name-based target picker. Discovery's active indicator and expiry remain visible in both modes.

Warnings, failed operations and recovery remain visible in Simple; **Review in Advanced** opens the relevant screen. Pending recovery also retains its direct recovery button. Changing modes changes presentation only: it does not apply settings, restart monitoring or change discovery. Unapplied settings remain in the editor across mode and screen changes; review them before applying. If a screen is unavailable in the selected mode, the app returns to Dashboard. The preference is stored in app preferences on this Mac.

Settings are read without changing the file. Choose a saved contact by name, then **Review changes** and **Apply**. The UUID candidate is hidden, not a verified contact ID. Apply resolves the selected handle, checks the name has not changed, and validates the candidate using the Node executable from the owned watcher agent and the backend's `config validate` command. The app preserves unedited configuration keys and values, but the backend rejects unsupported keys; if validation fails, nothing is saved. The app checks for external edits and refuses to overwrite a changed file; reload and review again. It writes the config atomically, keeps one private backup in `helper/data/config.json.bak`, then restarts only the watcher. If the watcher does not produce a new heartbeat with a live new PID within 45 seconds, it restores the prior config and retries; a concurrent edit or a second failure is reported rather than silently overwritten. The backup contains your private configuration. As with other non-cooperating file editors, a tiny race remains between the final change check and atomic rename.

If Apply fails, Settings and Diagnostics offer **Copy diagnostic details**. The report includes the failure category, agent and resolved Node paths, path-match result, exit code and output summaries; raw command output and configuration values are withheld. Review paths before sharing. An unsupported-validation error means the adopted checkout needs the update above.

Start loads the existing owned Chrome and watcher LaunchAgents if needed. Stop confirms and **unloads** both for this login, without deleting their plists or using persistent `launchctl disable`: monitoring is off and activity can be missed until Start or the next login. Restart restarts Chrome then the watcher; activity can be missed during the gap. These actions refuse agents not owned by the adopted checkout and report errors rather than installing them. If agents are not installed, run the existing Terminal install-agent flow. They do not spawn separate browser or watcher processes from the app. A new watcher heartbeat and a live PID do not prove process identity or event delivery.

Open Snapchat Web checks that the loopback listener belongs to the expected Chrome executable using `~/SnapChrome`. If the page is already open it does nothing; otherwise it asks that existing browser's local debugging endpoint to create only the Snapchat Web page. It never opens a conversation. If Chrome is stopped or its profile cannot be verified, it refuses and suggests Start. Local debug-port access remains powerful and must never be exposed to a network.

The app reports PID liveness, heartbeat, the loopback debugging endpoint and loaded-agent state independently. PID identity and restart policy are not verified; a hooked page does not establish sign-in, and **notification delivery is never verified**. A healthy overall state means recent checks, not guaranteed detection. History's processed state is unknown because the backend does not record it; the latest 500 events and 100 health records are displayed. The app shows saved contact names but not notification bodies or conversation tags. It reads the existing SQLite history in read-only mode; SQLite may need its existing WAL/shared-memory files.

### Names, discovery and privacy

In **Contacts**, nickname the current target immediately, or explicitly start discovery for 10 minutes, 1 hour, or 24 hours. Discovery expires in the watcher even if the app closes, can be stopped at any time, and has an app-wide indicator. It can miss events. Non-target discovery requires exactly one UUID candidate extracted from the notification **tag**. For the current target, it uses the existing target match against UUID candidates extracted from the notification tag or data, including when the tag contains no candidate. Target processing happens first and is not suppressed by discovery. Candidates are unverified and are not proof of a person; a group title may be a group rather than an individual. Multiple titles for a candidate or the same title for multiple candidates are flagged; duplicate displayed names receive numbered labels. The pre-existing `watch --discovery` option is separate: it records field shapes, not contact names, and does not enable name discovery.

`helper/data/contacts.sqlite` is local and mode 0600. It stores a random opaque handle, UUID candidate, optional user nickname, first/last observation times and count, observed titles and their counts, and whether an entry is retained. A nickname for a legacy name-only target uses a local hash key instead of a candidate. New target history events can store a snapshot of the displayed label and the event nonce in this private contacts database; old events are not retroactively renamed, and forgetting the contact removes these labels. `contacts-discovery.json` stores the opt-in start and expiry only. While discovery is active, `contacts-discovery-diagnostic.json` retains only the latest target and non-target classification, tag-candidate count category, match booleans and outcome; it contains no names, UUIDs, tags or bodies. Stop discovery to delete it. Names and candidates are not included in status, diagnostics, or history exports. No message body is added to the contacts store.

While discovery is active, `node helper/cli.js contacts diagnostic` reads this value-free summary and contact/observation counts without changing the database; a null event means no diagnostic was captured in the current window, not proof that no notification occurred. In the managed layout run it with the managed Node and `SNAP_HOME` set to the managed `helper` directory.

The existing notification hook still reads the title, notification body, tag and data in the Snapchat page and sends the title, body, extracted UUID candidates and field shapes to the local watcher over CDP. The watcher uses the body for event classification and the title for display-name fallback matching and opt-in name discovery; normal event/history records do not contain the body or title. Separate `--raw` capture is an explicit opt-in that can store both. While contact discovery is active, non-target notifications are excluded from normal event history and raw output, and cannot trigger automations. With discovery off, the existing history and raw-capture settings continue to apply.

Unselected discoveries without nicknames expire after 14 days; the watcher checks retention hourly and the app also checks when listing contacts. Selected or nicknamed contacts persist until forgotten. **Forget** and **Forget all** delete contacts, observed names and local history labels, use SQLite `secure_delete` and `VACUUM`, and do not change the configured target. Discovery may observe a forgotten contact again unless stopped. This removes data from the live database and its SQLite free pages, but cannot guarantee physical erasure from APFS snapshots, storage media, old raw logs, or backups. Inspect and separately remove copies you no longer need.

LaunchAgents require a logged-in GUI session; no monitoring occurs before login, while the machine sleeps, or while the watcher is stopped. FileVault may prevent reaching login until unlocked; a locked screen after login is different. No alerts can run during shutdown or sleep, and sleep-gap start times are approximate. A hooked `/web` page may still be signed out. UUID candidate semantics and delivery are not proven, and group chats are out of scope rather than reliably filtered.

### Optional managed migration

The existing checkout is still the default. Migration is **never automatic**: in Diagnostics, choose **Move to managed runtime…**, review the preview, and explicitly confirm. Back up the checkout data, config and two LaunchAgent plists first, including a SQLite-consistent backup of history. Migration requires both owned agents to be loaded and the monitor healthy, valid config, free disk space, known regular data files, and a writable new destination. It copies, never moves, the config and data to `~/Library/Application Support/SnapchatNotify/helper/`; it backs up the old plists and config under `migration-backup/`. The SQLite backup includes committed WAL data and is checked for integrity and matching event/health/trigger counts. If present, the contacts database gets a separate verified backup, and the discovery state is copied. Locks and the old ownership record are not copied. Existing raw captures, if present, are copied privately; their contents are not displayed. Unknown files in `helper/data` make migration refuse rather than omit them.

The history backup first copies the stopped database and any WAL into a private temporary directory, verifies the source files did not change during the copy, and opens only that copy read-write. SQLite reconstructs its transient shared-memory index; the original database is never opened for writing. The temporary copy is removed after backup or during interrupted-migration recovery.

The app copies its verified Node and backend to `~/Library/Application Support/SnapchatNotify/runtime/`, verifies hashes after copying, and removes quarantine only from those copied runtime files. It stops both old agents before replacing their plists, then loads the same labels against that stable runtime and data directory. It verifies a fresh live watcher PID/heartbeat and monitor recovery. The app itself remains only an interface: launchd is still the sole supervisor, and moving or quitting the app does not stop monitoring. **Activity may be missed during the switch.** The checkout and its data remain; its agent plists are backed up rather than deleted.

If migration fails, it attempts to restore the original agents. Diagnostics offers **Copy migration diagnostic**, including the failed backup step and numeric SQLite or POSIX error code without database contents. If interrupted or recovery fails, the app blocks controls and settings and offers **Recover migration** on the next launch; do not manually start other copies while recovering. It refuses to overwrite agent files changed by another process. Recovery keeps the managed files and backups, even on failure. If preparation failed before a journal was written, monitoring was not stopped; inspect and preserve the incomplete `~/Library/Application Support/SnapchatNotify` folder before moving it aside manually to retry. Never remove it if it contains data you need.

To revert a completed migration manually, first stop both agents using the app and confirm monitoring is off. Back up the managed folder separately; **events recorded after migration remain there and are not merged into the old checkout**. Restore each plist from `migration-backup/` to `~/Library/LaunchAgents/` (do not overwrite plists changed by another application), choose the original checkout in Diagnostics, then Start and verify the original watcher and Chrome. Do not copy the old config over a newer externally edited file. The managed folder and both histories remain until you explicitly deal with them. A fresh-install wizard is not yet implemented.

### Managed runtime updates

Installing a newer app does **not** automatically update the managed backend. In Diagnostics, select **Preview runtime update…**, review the Node and backend versions, changed files, and history and contacts schemas, then confirm **Update**. Both owned agents must be running and healthy. Take a private backup of the managed directory and SQLite-consistent snapshots of history and any contacts first. Monitoring stops during the update and activity may be missed.

The app copies and verifies the new runtime, privately backs up the old runtime, both agent definitions, ownership manifest, history and existing contacts, stops the existing two agents, swaps the runtime, rebinds the agent hashes, then restarts and verifies the same agents. The stopped databases and any WAL or rollback journals are first copied into private snapshots; only those snapshots are opened read-write. If the update fails, recovery restores the previous runtime and agents and, if a schema changed, the relevant verified database backup. A private copy of the newer database is retained before such a restore, so its later records are not merged into the restored database. Backups remain in the private `.runtime-update-*` directory and can contain contact names. If interrupted, the app blocks controls and offers **Recover runtime update**; do not start other watcher copies while recovering. Diagnostics can copy a sanitized update failure and numeric SQLite or POSIX backup code.

For manual CLI use, an absolute `SNAP_HOME` relocates config to `$SNAP_HOME/config.json` and writable state to `$SNAP_HOME/data/`; without it, the legacy checkout layout is unchanged. `status --json` identifies the layout without exposing its path. Managed agents set `SNAP_HOME` themselves.

For development-only simulated data, create a **new** absolute fixture directory using `node app/create-fixture.js /absolute/new/path healthy` (Node 22.13+), and launch the app with `--fixture /absolute/new/path`. Fixture mode labels itself as simulated and never probes real agents or Chrome. `degraded` and `down` fixtures can be generated instead of `healthy`; do not point fixture mode at real data. The fixture accepts `--fixture-state down` to simulate an unreachable debug endpoint.

## Quick start on the Pro

The notification watcher is the primary tool; the older chat-list extension is **optional and not required**. The watcher is experimental and can miss or misidentify activity. Group conversations are out of scope. See [feasibility](FEASIBILITY.md).

From the repository root, update the branch and edit the existing private config. For a first installation, copy `helper/config.example.json` to `helper/config.json` without overwriting an existing file, and set a target UUID candidate or temporary target name. Node 22.13+ and Chrome are required. See the [fresh setup guidance](TRANSFER.md#brand-new-setup).

```sh
git pull --ff-only
```

```sh
open -e helper/config.json
```

For manual use, launch Chrome, sign in personally if needed, and run the watcher in a separate Terminal:

```sh
sh scripts/start-snap-chrome.sh
```

```sh
node helper/cli.js watch --discovery
```

Alternatively, after stopping the manual watcher and quitting the dedicated Chrome process, explicitly install per-user LaunchAgents; they launch both at login and restart them on exit:

```sh
node helper/cli.js install-agent
```

```sh
node helper/cli.js agent-status
```

```sh
node helper/cli.js status
```

Installation is never automatic. See [LaunchAgents and gap alerts](#launchagents-and-gap-alerts) for configuration, verification, limitations, and uninstall. Do not run manual and agent-managed watchers together.

## Notification watcher reference

This is a **separate experiment**. The user observed notification events from two contacts in a controlled live test; the developer has not run it against Snapchat. It watches notification API calls using Chrome's debugging protocol and records attempts, not proof that a notification was displayed or delivered. It does not navigate, click, open conversations, or send messages. Optional user-configured actions are **off by default**. It cannot catch events that do not pass through the hooked JavaScript APIs, occurred before attachment, or happened during a disconnect.

**Security:** A Chrome debugging port lets any local process control that browser and access the signed-in profile. The helper connects only to `127.0.0.1:9222` and rejects a different browser WebSocket host; use only the dedicated `~/SnapChrome` profile on a trusted Mac. Closing that Chrome process closes the port until it restarts; an installed agent will restart it. Never expose or forward the port to a network. The launch script starts a real Chrome browser and opens Snapchat; run it yourself, not as part of the tests.

### Setup and run on the Pro

Run these commands from the root of this repository. For manual operation, Terminal windows must remain open; the optional agents are an alternative.

1. Update the branch and check Node.js. The watcher requires **Node.js 22.4 or newer** with built-in WebSocket. Use **Node.js 22.13 or newer** for built-in SQLite without the experimental SQLite flag; Node 26 on the Pro works. No dependencies need installation.

   ```sh
   git fetch origin
   git switch masong1056-snapchat-web-research
   git pull --ff-only
   node --version
   ```

   GitHub authentication may be needed for `git fetch`/`git pull`. Alternatively, transfer a ZIP of the updated branch from the Air and use its extracted repository root; the ZIP does not include your private config or logs.

2. Create the local, gitignored configuration and open it for editing:

   ```sh
   cp -n helper/config.example.json helper/config.json
   chmod 600 helper/config.json
   open -e helper/config.json
   ```

   The copy command leaves an existing config alone. Set `targetUuid` to a candidate independently corroborated in your own testing, or use a temporary `targetName` as described in the [fresh setup guidance](TRANSFER.md#brand-new-setup). A UUID candidate is not a verified conversation or person ID. Existing single-target configs remain valid. The app can migrate them on an explicit list edit to `targets`, an array of up to 10 objects with `uuid`, `displayName`, `confirmed`, and `enabled`. Do not mix the list with legacy target fields; an empty list watches nobody. Update an installed managed runtime before applying a list change. Names remain in the private local config and are not included in normal logs.

3. In the first Terminal window, start the dedicated Chrome profile:

   ```sh
   sh scripts/start-snap-chrome.sh
   ```

   Sign in to Snapchat yourself and allow notifications if needed. If that dedicated profile is already running, close its Chrome process first and restart it with this command so the debugging flags take effect. Chrome 136 and newer require a non-default user-data directory for remote debugging. Do not copy credentials or use another person's account.

4. In a second Terminal window, from the same repository root, start the watcher in shape-only discovery mode:

   ```sh
   node helper/cli.js watch --discovery
   ```

   Leave it running. It reconnects after Chrome restarts. Look for `cdp-connected`, `target-attached`, and `hook-installed` records; `hook-unavailable` or `hook-install-failed` means the intended observation point was not installed. Discovery records only allowed option key names, types and lengths, not their values.

5. In a third Terminal window, from the same repository root, follow the local records:

   ```sh
   node helper/cli.js tail --follow
   ```

   With a cooperating contact, send a Chat, a Snap and a call, including another Chat while the row already shows `New Chats and Snaps`. Compare the displayed event types, `is_target`, `identity_basis`, and `hook` with your own ground truth. Test a non-target contact too. Press Ctrl+C in each Terminal window to stop its process.

6. To export the JSONL log without overwriting an existing file, run from the repository root:

   ```sh
   node helper/cli.js export "$HOME/Desktop/snap-notification-events.jsonl"
   ```

The normal log is append-only at `helper/data/events.jsonl`; it is gitignored and contains no notification titles, bodies, or contact names. Contact matching first looks for UUID-shaped values in notification `tag`/`data`; those values have **not** been verified as conversation IDs. Only when no UUID candidate is available does it compare the configured display name in memory. Name collisions and unrelated UUIDs can cause incorrect or unconfirmed matches; `is_target: false` includes unconfirmed identity.

### LaunchAgents and gap alerts

These are user-level agents in the logged-in `gui/<uid>` domain, not system services. No `sudo` is needed. The install command validates the existing config, resolves the current Node executable and checkout, writes two owned plists under `~/Library/LaunchAgents`, and loads them. It refuses to overwrite unrelated or changed files; rerunning is safe. It never runs automatically on pull. Chrome uses `/Applications/Google Chrome.app`, `~/SnapChrome`, and the loopback debugging port. The watcher retries while Chrome starts. Both agents restart on exit with a 30-second launchd throttle.

Stop any manual watcher and quit its dedicated Chrome **before installation**, to prevent a duplicate profile or watcher. Run the install command from this checkout:

```sh
node helper/cli.js install-agent
```

Sign in yourself when Chrome opens. To inspect agent loading and the monitor separately:

```sh
node helper/cli.js agent-status
```

```sh
node helper/cli.js status
```

To verify restart, quit the dedicated Chrome normally, wait for the agent to bring it back, then inspect status and the health records. Depending on timing, restart may take longer than the 30-second throttle. A `gap-started` and `gap-recovered` can be logged even if the outage is too short to produce a down alert. Test the Chrome restart behavior on the Pro; it has not been live-tested by the developer.

```sh
node helper/cli.js history list 50
```

At boot there is no GUI agent until this macOS user logs in; FileVault may require unlocking before login. Screen lock is not logout, but does not guarantee delivery. Mac sleep, shutdown, lost network, expired login, or an inaccessible GUI session can interrupt monitoring. Nothing here bypasses the lock screen, wakes the Mac, or keeps it awake. The watcher cannot alert while it is stopped or the Mac sleeps; it records an approximate gap after recovery.

The agent runner writes bounded logs in gitignored `helper/data/agent-logs`: each current log and its one `.1` rotated copy are capped at 512 KiB. Chrome output is discarded; watcher diagnostic output is captured. Separate event JSONL remains append-only and is **not** rotated or limited by these agents. SQLite retention does not limit JSONL.

`status` reports `healthy` (debug connection and a hooked `/web` page), `degraded` (a gap shorter than the threshold), or `down` (a longer gap or stopped watcher), plus reason, last healthy time, current gap duration, and last gap duration. `debug-port-unreachable` covers Chrome closed *or* an unreachable debugging port; `page-missing` / `page-unattached` cover missing, redirected, or unhooked pages. **Sign-in is always `unknown`**: if a signed-out page remains at `/web` and accepts the hook, this health check cannot distinguish it from a signed-in page. A healthy status does not prove notification delivery. Restart and sleep gaps use the last heartbeat as an approximate start.

To test generic notifications, set `monitor.gapSeconds` to `10`, `monitor.alerts.enabled` to `true`, and `monitor.alerts.dryRun` to `true` in the local config. Optionally set `monitor.alerts.cooldownSeconds` to `0` for this controlled test. Stop and reinstall the agents to load config changes:

```sh
node helper/cli.js uninstall-agent
```

```sh
node helper/cli.js install-agent
```

Close the Snapchat Web tab manually while keeping Chrome running. Wait more than 10 seconds, check status and history for `gap-down` and `alert-dry-run`, then reopen Snapchat Web manually and look for `gap-recovered` and a recovery `alert-dry-run`. For a live generic macOS notification, set `monitor.alerts.dryRun` to `false` and repeat the uninstall/install and test. macOS notification permissions or Focus may prevent display. Restore a suitable `gapSeconds` (default 120) and cooldown (default 300), or set `enabled` to `false`, then restart the agents again. Alerts carry no names or message text. Different down/recovery transitions have separate cooldowns; a transition is queued if an alert is still running, with older queued transitions superseded. Alert attempts and outcomes are health records.

To completely remove both agents and stop their managed processes, from this checkout run:

```sh
node helper/cli.js uninstall-agent
```

The command leaves private config, profile, history and logs intact. It verifies its ownership manifest and plist hashes before removal. If the checkout, Node installation, or files have moved or been altered, it refuses unsafe changes; use the original checkout and restore the owned files before uninstalling. A missing or malformed lock recovery file can also require the cautious manual inspection described below.

### Local history and filtering

The default SQLite history is `helper/data/history.sqlite`. The default `history.targetOnly: true` retains only events matched to the target; `history.eventTypes` controls the types retained and eligible for triggers. Health and trigger records are retained regardless of those filters. `history.retentionDays` defaults to 30, is applied at startup and roughly daily while running, and applies to SQLite only. The existing JSONL remains append-only and records all contacts by default for debugging; set `history.jsonlAll` to `false` to apply the event filters there too. Neither changing filters nor retention retroactively deletes JSONL. Stop and restart the watcher after changing the config.

The SQLite database uses WAL so its CLI can read while the watcher writes. If SQLite is unavailable, locked, corrupt, or fails, the watcher reports `history-error` and keeps eligible records in JSONL; it retries opening SQLite after 30 seconds. History may have gaps until you import. If the database is corrupt, stop the watcher and all history commands, preserve `history.sqlite` and any `history.sqlite-wal` / `history.sqlite-shm` files together outside `helper/data`, then run `history import` to create a fresh database from JSONL. On Node 22.5–22.12, use `node --experimental-sqlite` for SQLite commands and watching. Node 22.4 can watch into JSONL only; its history commands cannot run.

From the repository root, while the watcher is running or stopped:

```sh
node helper/cli.js status
node helper/cli.js history list 50
node helper/cli.js history export json "$HOME/Desktop/snap-history.json"
node helper/cli.js history export csv "$HOME/Desktop/snap-history.csv"
node helper/cli.js history import
```

`status` also includes the last connection health, event, and trigger in JSONL; its health state is not a guarantee of delivery. History exports refuse to overwrite existing files. `history import` reads the existing JSONL, applies current filters and retention, skips duplicate records, and never executes triggers. It does not assign a contact UUID to old records because their original configuration is unknown. An optional filename after `import` selects another original JSONL file. The sanitized `export` output redacts UUID-shaped identifiers and is **not re-importable**; preserve the original private JSONL for recovery instead. SQLite, JSONL, trigger state, config and exports are private; exports are not automatically deleted.

`node helper/cli.js status --json` emits a versioned, compact machine-readable object (`schema_version: 1`). It includes connection, reason, health and gap timestamps/durations, `signed_in: "unknown"`, lock presence, and sanitized last event/trigger summaries. Missing summaries are `null`; UUIDs, nonces, names, notification text, and discovery shapes are omitted. Human-readable status also redacts UUID-shaped values.

Only one watcher may run per checkout. A lock prevents multiple watcher processes from executing duplicate actions. A valid lock belonging to a dead PID is recovered automatically; PID reuse, a malformed lock, or a stale `watch.lock.reclaim` requires manual review. Inspect `helper/data/watch.lock`, check its PID with `ps -p PID -o pid=,command=` (replace `PID` with the number in the file), and confirm no watcher for this checkout is running. Only then remove the specific stale lock or reclaim file from `helper/data`. Never remove either if unsure.

### Safely try automation

**Important:** `uuid-candidate` is not proven to be the conversation ID or sender. A matched candidate can be wrong, especially with groups or changed Snapchat behavior. The user must independently corroborate the UUID and accept this risk before entering it in `confirmedTargetUuid`; otherwise leave triggers disabled. Display-name-only matches never fire triggers. Do not use this experiment for consequential actions or rely on it for complete coverage.

1. From the repository root, create a harmless script that appends only the coarse event type and time to a local test file. The `cat` command below overwrites `~/SnapNotify/test-trigger.sh` if it already exists.

   ```sh
   mkdir -p "$HOME/SnapNotify"
   cat > "$HOME/SnapNotify/test-trigger.sh" <<'EOF'
   #!/bin/sh
   printf '%s %s\n' "$SNAP_OBSERVED_AT" "$SNAP_EVENT_TYPE" >> "$HOME/SnapNotify/trigger-test.log"
   EOF
   chmod 700 "$HOME/SnapNotify/test-trigger.sh"
   printf '%s\n' "$HOME/SnapNotify/test-trigger.sh"
   ```

2. Stop the watcher with Ctrl+C. Run `open -e helper/config.json` from the repository root. Add the `confirmedTargetUuid`, `history` and `trigger` fields from `helper/config.example.json` if your older config lacks them. After independently corroborating the target, set `confirmedTargetUuid` to the same UUID as `targetUuid`, `trigger.enabled` to `true`, and `trigger.script` to the **absolute path** printed above. Leave `trigger.shortcut` empty and `trigger.dryRun` **true**. JSON does not expand `~` or `$HOME`. Save the file.
3. Restart `node helper/cli.js watch --discovery` from the repository root. Have the target send a Chat; run `node helper/cli.js history list 50` or `node helper/cli.js tail` in another Terminal. A `dry_run` trigger record means it would have run; the script was not executed. Confirm a non-target contact does not produce a trigger. If the event is not `identity_basis: "uuid-candidate"` or accuracy is unclear, stop here.
4. Only after the dry run is satisfactory, stop the watcher, set `trigger.dryRun` to `false`, save, and restart the watcher. Send a target Chat, then inspect the harmless output:

   ```sh
   cat "$HOME/SnapNotify/trigger-test.log"
   node helper/cli.js status
   node helper/cli.js history list 50
   ```

   A `started` record followed by `success`, `failure`, or `timeout` describes each execution. The default 30-second cooldown is per event type, shared by configured actions, so wait at least 30 seconds between same-type tests.
5. To try a real Shortcut after reviewing it in the Shortcuts app, stop the watcher, set `trigger.shortcut` to its exact name and `trigger.script` to `""` (or configure both deliberately). Set `trigger.dryRun` back to `true`, restart, and repeat the dry run. Only then set it to `false` and restart to run it. macOS may request permissions. To disable actions, set `trigger.enabled` to `false` and restart.

The trigger defaults to disabled and dry-run, and defaults to Chat, Snap, calling and missed-call events; `typing` runs only if explicitly added to `trigger.eventTypes` and permitted by `history.eventTypes`. Even with `history.targetOnly: false`, triggers require a positive UUID-candidate match and explicit confirmation. Unknown config keys, invalid types, a relative script path, or enabling without a confirmed UUID and action are rejected.

`trigger.eventTypes` is one shared allowlist for **both** the configured Shortcut and script. The default example below runs either configured action for Chat, Snap, calling and missed call, but not typing. Remove types to exclude them; adding `typing` explicitly enables it. A type must also appear in `history.eventTypes`. The notification triggers and the separate `monitor.alerts` settings are independent.

```json
"eventTypes": ["chat", "snap", "calling", "missed_call"]
```

Actions use `execFile` argument arrays, never shell interpolation of notification data. Each action receives only `SNAP_EVENT_TYPE`, `SNAP_OBSERVED_AT`, `SNAP_IS_TARGET`, and `SNAP_NONCE`, plus minimal `HOME`, `PATH`, and `TMPDIR` environment variables. Scripts receive no stdin; Shortcuts receive only explicitly selected input fields as JSON text, or no input if none are selected. Stdout and stderr are drained into a bounded buffer and discarded, not saved. With multiple targets, cooldowns are per target and event type; legacy single-target cooldowns and the latest 2,000 event nonces persist across restarts. Different hooks can report the same underlying activity with different nonces, so the cooldown is not perfect deduplication. Repeated nonces, cooldown and overlapping same-kind actions are logged as skipped. Dry runs also consume cooldown.

`trigger.timeoutSeconds` sets the timeout for both actions (default 30 seconds; allowed range 1–3600). A Shortcut waiting for a UI prompt can exceed it; adjust the value and restart the watcher if needed. Timeout kills the launched process but cannot guarantee termination of descendants or an already-started Shortcut; a crash can leave an attempt without an outcome. SQLite or JSONL logs contain attempts and outcomes but not names or notification text. If trigger state cannot be saved, actions fail closed.

For exceptional troubleshooting only, `node helper/cli.js watch --discovery --raw` explicitly opts into storing notification title and body (up to 512 characters each) in the separate gitignored `helper/data/raw.jsonl`. **These may include names and message previews.** Stop the watcher first, then run `node helper/cli.js purge-raw` from the repository root to delete that file. Exported copies or backups are not removed. Keep the local config, logs and exports private.

The watcher uses target discovery and explicit flattened attachment to Snapchat page/service-worker URLs. CDP's auto-attach filter has no URL restriction, so blanket auto-attach is deliberately not used. A target can navigate between checks; the watcher rechecks and detaches on observed navigation, and injected code independently checks the origin, but this is not an atomic security boundary. Do not use the debugging profile for unrelated browsing.

Run both offline test sets from the repository root with:

```sh
node --test tests/*.test.js helper/tests/*.test.js
```


## Optional legacy chat-list extension

This earlier proof of concept is independent of, and **not required by**, the notification watcher.

This Chrome extension records changes it observes in Snapchat Web's chat-list rows. It is an experiment, not a verified or complete activity detector. **It has not been tested against Snapchat by the developer.** See [feasibility and test checklist](FEASIBILITY.md) and [research](../RESEARCH.md).

It reads only the conversation UUID, status label, and timestamp from matching rows. It stores UUIDs for all observed conversations and locally records classified changes and monitor health. It does not read names or open conversations, run actions, or transmit data. By default unknown status labels are discarded and recorded only as `unrecognized`.

### Load the extension

1. In Chrome, create or select the dedicated **Snap Test** profile. Keep it separate from everyday browsing.
2. Open `chrome://extensions` in that profile, enable **Developer mode**, select **Load unpacked**, and choose the `extension` folder inside this checkout.
3. In that profile, open `https://www.snapchat.com/web` and sign in yourself if necessary. After loading or reloading the extension, reload the Snapchat page with **Cmd+R** so the content script is injected. Keep Snapchat in a dedicated, unminimized window. A covered window worked in the user's earlier manual observations; a background tab or minimized window did not update until restored.
4. Open Chrome's Extensions menu and select **Snapchat Chat List Monitor**. The popup shows the loaded extension version, observed conversation UUIDs and the latest 50 records. Check the version after reloading the extension, then reload the Snapchat page as described above. The extension requires access to `www.snapchat.com` because Chrome host permissions are origin-wide; its content script additionally restricts operation to the `/web` path.
5. To identify your target, use the UUID already identified in your own controlled testing, or manually inspect the desired chat-list row in Chrome DevTools and find the UUID in its `aria-labelledby` `title-...` / `status-...` IDs. Do not open the conversation. Copy only the UUID, enter it in the popup, and select **Save target**. An empty field unsets it. Changing the target affects future records only.
6. With a cooperating contact, generate controlled activity without opening conversations. Select **Reload records** in the popup to re-read the stored log; this does not reload the Snapchat page. Use **Export JSON** or **Export CSV** to save the complete retained local log to your usual Chrome download location. The export can contain contact UUIDs and activity times; handle it as private. **Clear log** deletes stored event and health records only after confirmation; target and observed UUIDs remain, and new records may appear immediately.

On each page load, the first observation of each row is a baseline, not an event. New rows first seen later are also baselined, so their first activity can be missed. Changes to unread states can be coalesced; events are observations, not message counts. A `snap` or `chat` inferred from a combined status is explicitly marked `inferred`. Each event indicates whether the normalized status, datetime, or both changed. Unknown status text is not stored by default; an ephemeral keyed fingerprint permits detecting changes between unknown labels and is never logged. Each observed status transition gets a random deduplication token, so separate transitions with an unchanged timestamp are not collapsed; unchanged re-scans emit nothing.

Returning from a calling or unrecognized state to the exact previous status and timestamp records `state-restored` health, not a new activity event. A missing timestamp during ringing is treated as unchanged or unknown.

**Optional diagnostics:** the popup can enable local storage of the first 40 characters of unrecognized status labels. Labels may contain message previews: leave this off unless you accept that risk. Turning it off deletes diagnostic text from retained records; previously exported files are not changed.

The local log persists across Snapchat page reloads and Chrome restarts. It retains the most recent 2,000 health and event records; deduplication only covers event keys still in that window. A reload retakes the row baseline but does not clear the log or replay missed activity. Clearing the log also clears its retained deduplication keys. If Chrome reports an extension error or the popup shows a storage error, monitoring may be incomplete.

### Run the unit tests

With Node.js installed, open Terminal, change to the root directory of this checkout, and run:

```sh
node --test tests/*.test.js
```

This runs the local built-in Node test runner; it does not open Snapchat or contact the network. The unit tests do not establish that the current Snapchat page works with this extension.

