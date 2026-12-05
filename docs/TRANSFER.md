# Moving to another Mac and fresh setup

How to get Snapchat Notify running on a different Mac, or on a Mac you want to start over on. See the [README](../README.md) for requirements and limits, the [user guide](USER-GUIDE.md) for everyday use, and [privacy](PRIVACY.md) for what the files contain.

## New Mac or fresh start (recommended)

1. Install the app on the new Mac (build it with `sh app/build-app.sh` or copy the ZIP privately) and open it; see [Install and first launch](../README.md#install-and-first-launch). Because the app is ad-hoc signed and not notarized, macOS 15 may block it: use **System Settings ▸ Privacy & Security ▸ Open Anyway** (the right-click ▸ Open route is no longer available for this), and only for a copy you built or trust. If quarantine still blocks a copy you have inspected and trust, the optional command is:

   ```sh
   xattr -dr com.apple.quarantine "/Applications/Snapchat Notify.app"
   ```

2. Run the guided four-step setup ([README](../README.md#first-time-setup-four-steps)): sign in to Snapchat yourself in the app's private Chrome window, find and select the person, and optionally pick a Shortcut.
3. Install the Shortcut you want in the Shortcuts app on that Mac first; Shortcuts are not part of the app and are not copied.
4. A fresh setup of the current build needs no runtime update.

**What carries over: nothing automatically.** Do not copy browser credentials or the old Mac's LaunchAgent files; their paths and hashes belong to the old machine. People must be selected again (UUID candidates can be re-entered in Advanced ▸ People if you have them). The old Mac keeps its history. Do not run monitoring on both Macs at once for the same person, or you may get double actions; stop the old one first (**Stop** in the app, or **Remove Snapchat Notify data** if you are retiring it; see [Uninstall](../README.md#uninstall)).

**Not verified:** the app has no tested flow for importing a configuration or history from another Mac into a managed install. The legacy procedure below was written for the command-line checkout layout and has not been re-verified against the current app.

**Starting over on the same Mac.** **Remove Snapchat Notify data** (Settings) removes only what the app created, and leaves older setups (an older project folder, `~/SnapChrome`, older LaunchAgent definitions). A leftover older setup can block a fresh setup; the app inspects the Mac, fails closed and changes nothing when it cannot tell. See [troubleshooting](TROUBLESHOOTING.md#an-older-setup-blocks-a-fresh-setup).

## Legacy manual transfer (command-line checkout)

> **Legacy and not re-verified.** The rest of this page describes moving a command-line checkout or older managed install between Macs with shell commands, `install-agent`, a script path and dry runs. These steps predate the guided setup. The app no longer shows dry run or script path, and a restored legacy checkout is classified by the app as an existing earlier setup (reused if complete). Treat the commands as a reference, not a tested procedure for the current app.

These are manual steps, not an app-only setup wizard. Run commands only on the indicated Mac. Use a trusted private transfer; configuration and databases contain names and identifiers. Never paste them into a chat. Two SQLite snapshots taken separately are each consistent, but are not an atomic pair: pause discovery, settings changes and contact activity while taking them. Changes after the snapshots stay on the old Mac. The old Mac remains the rollback copy; do not erase it until the new setup is verified.

## App build and prerequisites

1. **Air:** From this checkout, build with Xcode and network access to the pinned Node downloads. The result is a universal app ZIP. The build verifies pinned SHA-256 hashes, not the Node release signature.

   ```sh
   sh app/build-app.sh
   ```

2. **Air:** Open the output folder and AirDrop `Snapchat Notify.zip` privately to the other Mac.

   ```sh
   open app/build
   ```

3. **Other Mac:** Requires macOS 15+, Google Chrome in `/Applications`, a logged-in GUI session, an independently installed Node 22.13+ at a stable path, the same source revision, and the intended Shortcut installed and authorized in Shortcuts. A script configured on the old Mac must also exist at an appropriate absolute path or be changed. Extract the ZIP and use Finder to quit and replace `/Applications/Snapchat Notify.app`. The app is ad-hoc signed, not notarized: on macOS 15 use **System Settings ▸ Privacy & Security ▸ Open Anyway** (right-click ▸ Open is no longer available for this). Only after inspecting and trusting your build, if quarantine blocks it, the optional command is:

   ```sh
   xattr -dr com.apple.quarantine "/Applications/Snapchat Notify.app"
   ```

   Sign in to Snapchat yourself in the new Mac's dedicated `~/SnapChrome` profile when its Chrome agent opens it. Do not copy browser credentials. No alerts run while the machine or watcher is down, and nothing prevents sleep.

## Move an existing managed install

4. **Pro:** With the existing managed watcher running, discovery stopped and settings unchanged, create a new private transfer folder and SQLite-consistent snapshots. This reads the live databases; it does not copy their live WAL files. It fails if the folder exists or a snapshot/integrity check fails. If the read-only source cannot be opened, stop and preserve the original database and sidecars; do not open the original read-write just to force a backup. Paths below assume the home directory does not contain a single quote; if it does, use a safely quoted SQLite backup destination instead.

   ```sh
   ( set -eu; umask 077; src="$HOME/Library/Application Support/SnapchatNotify/helper"; dst="$HOME/Desktop/SnapNotify-transfer"; mkdir -m 700 "$dst"; cp -p "$src/config.json" "$dst/config.json"; for db in history contacts; do if [ "$db" = history ] || [ -f "$src/data/$db.sqlite" ]; then /usr/bin/sqlite3 -readonly "$src/data/$db.sqlite" ".backup '$dst/$db.sqlite'"; /usr/bin/sqlite3 "$dst/$db.sqlite" 'PRAGMA journal_mode=DELETE;' >/dev/null; [ "$(/usr/bin/sqlite3 "$dst/$db.sqlite" 'PRAGMA integrity_check;')" = ok ]; chmod 600 "$dst/$db.sqlite"; fi; done; chmod 600 "$dst/config.json"; printf '%s\n' "Private snapshots created: $dst" )
   ```

   This copies config and independently snapshots history and any contacts database. Event labels can refer to a slightly different point in history; inspect after transfer. It does not copy JSONL, raw logs, trigger cooldown state, discovery state, agent logs, locks, `agents.json`, plists, WAL or SHM files. Defaults for discovery and trigger cooldown state therefore restart fresh. Old raw logs and private backups remain on the old Mac.

5. **Pro:** Stop monitoring using the app, confirm it is stopped, then privately AirDrop the entire `SnapNotify-transfer` folder. This creates a monitoring gap; do not start a watcher on both Macs. Do not copy old LaunchAgent plists or ownership manifests: their paths and hashes belong to the old machine. Do not share the transfer folder.

6. **Other Mac:** Obtain the **same source revision** in a new checkout. For the current development branch, authenticated GitHub access may be required. Do not overwrite an existing checkout.

   ```sh
   mkdir -p "$HOME/GitHub" && git clone --branch masong1056-snapchat-web-research https://github.com/masong1056/snapchat-notify.git "$HOME/GitHub/snapchat-notify"
   ```

   If the branch has moved, check out the revision used to build the app before continuing. Future releases may use a different branch. Ensure no existing agent with these labels is installed; the installer refuses unowned or altered files.

7. **Other Mac:** Put the transferred folder at `~/Desktop/SnapNotify-transfer` and restore only into a new checkout with no existing config or data directory. This refuses to merge or overwrite existing data. The snapshots are private files, not exports.

   ```sh
   ( set -eu; umask 077; repo="$HOME/GitHub/snapchat-notify"; src="$HOME/Desktop/SnapNotify-transfer"; [ ! -e "$repo/helper/config.json" ]; [ ! -e "$repo/helper/data" ]; mkdir -m 700 "$repo/helper/data"; cp -p "$src/config.json" "$repo/helper/config.json"; cp -p "$src/history.sqlite" "$repo/helper/data/history.sqlite"; if [ -f "$src/contacts.sqlite" ]; then cp -p "$src/contacts.sqlite" "$repo/helper/data/contacts.sqlite"; fi; chmod 600 "$repo/helper/config.json" "$repo/helper/data/history.sqlite"; if [ -f "$repo/helper/data/contacts.sqlite" ]; then chmod 600 "$repo/helper/data/contacts.sqlite"; fi )
   ```

8. **Other Mac:** Review the copied private config, including Shortcut name and any absolute script path. Disable triggers until the intended Shortcut and target are verified; never share this file. Save valid JSON.

   ```sh
   open -e "$HOME/GitHub/snapchat-notify/helper/config.json"
   ```

9. **Other Mac:** In the logged-in GUI session, after stopping any manual watcher and dedicated Chrome, install the two **new legacy-checkout agents**. The installer uses this Mac's Node executable and checkout paths, creates a new ownership manifest and plists, and refuses conflicting files. It starts Chrome and the watcher.

   ```sh
   cd "$HOME/GitHub/snapchat-notify" && node helper/cli.js install-agent
   ```

10. **Other Mac:** Sign in manually in the dedicated Chrome window, open the app and choose this checkout if prompted. Check status and history, verify target identity with a cooperating contact, then deliberately re-enable and test the Shortcut in Settings. Stop and investigate if ownership or verification fails.

   ```sh
   cd "$HOME/GitHub/snapchat-notify" && node helper/cli.js status
   ```

11. **Other Mac:** Optional: once both owned agents are loaded and monitoring is healthy, use Advanced → Diagnostics → **Move to managed runtime**. Review and confirm the preview. The app creates new managed runtime-bound agent definitions and ownership hashes for this Mac; do not restore the old Mac's plists. This switch stops monitoring briefly. Take private backups first and use in-app recovery if interrupted.

12. **Rollback:** If the new Mac has not been migrated, stop it and use its checkout's `node helper/cli.js uninstall-agent` only if ownership checks pass. If migration or update is pending, use its in-app recovery; do not manually overwrite plists. For completed managed migration, see the cautious manual rollback in the [reference](REFERENCE.md). Keep both Macs' data: later records are not automatically merged. After confirming the new watcher is stopped, start the original Mac's owned agents from its app and verify; do not run both concurrently.

## Legacy brand-new setup (command-line)

This is the older command-line route. For a new setup with the current app, use the guided setup above instead; there is a guided setup now, but it creates a managed install, not a checkout. Stop any manual watcher and dedicated Chrome before installing agents.

1. **Other Mac:** Create a private config only if one does not already exist:

   ```sh
   ( set -eu; umask 077; cd "$HOME/GitHub/snapchat-notify"; [ ! -e helper/config.json ]; cp helper/config.example.json helper/config.json; chmod 600 helper/config.json )
   ```

2. **Other Mac:** Edit the config:

   ```sh
   open -e "$HOME/GitHub/snapchat-notify/helper/config.json"
   ```

   Set a target candidate from your own controlled testing. Alternatively, leave `targetUuid` and `confirmedTargetUuid` empty and set `targetName` to a unique placeholder that is not a real contact; keep triggers disabled. Save valid JSON.

3. **Other Mac:** Install the owned agents in the logged-in GUI session:

   ```sh
   cd "$HOME/GitHub/snapchat-notify" && node helper/cli.js install-agent
   ```

4. **Other Mac:** Sign in, choose the checkout in the app and explicitly start contact discovery. Have a cooperating person send a notification; if an observed name appears, independently verify it and choose it in Settings. Selection confirms the underlying candidate, but it is not proof of identity. If it does not appear, do not guess or enable triggers. Then configure and test a Shortcut with dry run before deliberately enabling it. This name-based bootstrap path is supported by the current validation and selection code but has not been live-tested on a fresh Mac.

The [watcher setup](REFERENCE.md#setup-and-run-on-the-pro) also describes the existing manual Chrome and CLI shape-diagnostic workflow. Stop manual processes before `install-agent`. Optional migration is separate.
