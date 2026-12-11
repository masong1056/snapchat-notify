# Snapchat Notify

Snapchat Notify is an experimental macOS app that watches **Snapchat Web** for activity from people you choose and can run an **Apple Shortcut** you pick when it sees some. Everything runs on your own Mac. There is no account, no server of ours and no telemetry.

> **Read the limits first.** Detection is best-effort. The app only sees what Snapchat Web shows to a browser, so activity can be missed. A healthy status does not prove that you are signed in or that every activity was delivered. Do not rely on it for anything important or safety-related.

## Contents

1. [What it does and does not do](#what-it-does-and-does-not-do)
2. [Requirements](#requirements)
3. [Install and first launch](#install-and-first-launch)
4. [First-time setup (four steps)](#first-time-setup-four-steps)
5. [Existing setups](#existing-setups)
6. [Everyday use](#everyday-use)
7. [Settings](#settings)
8. [Actions](#actions)
9. [Activity history](#activity-history)
10. [Status, gaps and limits](#status-gaps-and-limits)
11. [Where files live](#where-files-live)
12. [Privacy and security](#privacy-and-security)
13. [Uninstall](#uninstall)
14. [Troubleshooting](#troubleshooting)
15. [Build and development](#build-and-development)
16. [Testing status](#testing-status)
17. [Other documents](#other-documents)
18. [License](#license)

## What it does and does not do

**Does**

- Runs a separate Google Chrome window used only for Snapchat Web and watches the notifications Snapchat Web raises there.
- Recognises chats, Snaps, calls and missed calls from the people you selected and records that they happened (type and time, not message text).
- Optionally runs your **actions** (Apple Shortcuts and/or scripts, up to 10) when matching activity is detected.
- **Remote (preview, off by default, Advanced mode ▸ Remote Devices page):** can tell your own paired devices on your Tailscale network that activity happened, without names, ids or commands. The Remote client app is separate and available for macOS only for now; **Windows and Linux: coming later (not available yet)**, with no date promised. The helper part needs a runtime update. See [`docs/REMOTE.md`](docs/REMOTE.md).
- Starts its two background services when you log in and restarts them if they exit.

**Does not**

- Read or store your messages, or see your Snapchat password.
- Work while the Mac is asleep, shut down or logged out. Nothing in the app prevents sleep.
- Recover activity Snapchat never exposed to the browser.
- Verify that you are signed in to Snapchat. Sign-in is always shown as unknown.
- Identify people with certainty. A title or conversation signal is not proof of identity.
- Send anything off your Mac. Chrome and Snapchat still talk to their own services as usual.

## Requirements

- macOS 15 (Sequoia) or later, Apple Silicon or Intel (universal app).
- Google Chrome installed in `/Applications`.
- The Shortcuts app (part of macOS) if you want an action to run.
- A logged-in desktop session.

## Install and first launch

1. Open the downloaded `Snapchat-Notify-<version>.dmg` (from the project's GitHub Releases page once a release is published, or one you built yourself with `sh app/make-dmg.sh`) and drag **Snapchat Notify** onto **Applications**. If you have a `Snapchat Notify.zip` from `sh app/build-app.sh` instead, unzip it and move **Snapchat Notify.app** to `/Applications`. Optionally compare the DMG with the SHA-256 published beside it: `shasum -a 256 -c Snapchat-Notify-<version>.dmg.sha256` in the folder holding both files.
2. Open it. The app is **ad-hoc signed and not notarized**, so macOS may block the first launch. On macOS 15 the older right-click ▸ Open route is documented by Apple as no longer available for this; if the launch is blocked, go to **System Settings ▸ Privacy & Security**, find the message about Snapchat Notify under *Security*, choose **Open Anyway** and authenticate. Only do this for a copy you built or trust. The first launch can also fail with a generic error 5; if it does, try again after approving it as above.
3. Closing the window does not stop monitoring, because the background services are separate from the window. The menu bar icon (a bell) gives quick access to status and controls.
4. **Updating.** From version 1.1.0 the app checks GitHub for a newer release (the app menu has **Check for Updates…** and Settings has a switch for automatic checks, on by default). It always asks before downloading and installing, and installing replaces only the app. From version 1.3.3 the first launch of a new build also updates the monitoring runtime installed in the app's folder by itself, with a backup and automatic rollback, and the Overview says so (monitoring stops briefly and both services restart). Older versions, and a failed automatic attempt, need Advanced ▸ Diagnostics ▸ **Preview runtime update…** reviewed and confirmed by you. Version 1.0.0 has no updater, so install 1.1.0 yourself once. Updates are only found if the repository's releases are reachable without signing in, which means a public repository. See the [user guide](docs/USER-GUIDE.md#7-updating).

## First-time setup (four steps)

On a Mac with no earlier setup, the app opens a guided setup. The top shows "Step N out of 4".

1. **Welcome and review.** Explains what will be created. Choosing **Set up** creates the app's private files, a separate Chrome profile for Snapchat and two background services (see [Where files live](#where-files-live)), then starts them. Chrome's own "Welcome" and "default browser" prompts are switched off for this private browser only; the app does not turn on Chrome usage or crash reporting.
2. **Sign in to Snapchat.** Choose **Open Snapchat**, sign in yourself in the new Chrome window, then choose **I signed in — check connection**. This checks the browser connection only; it cannot confirm that you are signed in.
3. **Choose someone to watch.** Choose **Find people**. For up to 10 minutes the app lists conversations it sees; have the person send something, then pick them and confirm. You can **Continue without a person**, but nothing is watched until you add one in People.
4. **Add a Shortcut (optional).** Pick a Shortcut to run on matching activity, or **Skip for now** and add one later in Settings. See [Actions](#actions).

A final screen confirms setup is finished. If setup is interrupted, the app offers to continue and keeps what it already created.

## Existing setups

The app does not treat an existing installation as new. Before offering setup it looks for earlier components: its own folder, its two background-service files and older setups (an older project folder, and the older `~/SnapChrome` browser profile). It then behaves as follows.

- **Nothing found:** guided setup is offered.
- **A complete earlier setup found:** it is reused as it is, with its configuration, history and people. You can also choose **I already have a setup** and point the app at an older project folder.
- **Incomplete, unclear or interrupted:** the app says so, changes nothing and does not start a second setup. A leftover older setup can therefore block a fresh setup until you resolve it yourself.
- **Interrupted update, move or removal:** a recovery action is offered; do not start another watcher meanwhile.

The app refuses to act on background-service files or folders whose ownership it cannot verify.

## Everyday use

The sidebar has **Overview**, **People** and **Settings** in Simple mode, plus **Activity** and **Diagnostics** in Advanced mode. The mode only changes what is shown.

| Mode | Shows |
| --- | --- |
| **Simple** (default) | Overview, People, Settings, plain-language status and recovery notices. |
| **Advanced** | Adds Activity and Diagnostics, runtime updates and recovery tools, cooldown/timeout/gap settings, and entering a conversation signal (UUID) by hand in People. |

Keyboard: Command-R refresh; Command-Shift-S Simple; Command-Shift-A Advanced; Command-1 to 5 for Overview, People, Settings, Activity, Diagnostics. **Help ▸ Snapchat Notify Help** opens a short in-app summary.

**Overview** shows a headline (for example "Recent checks look good" or "Monitoring needs attention"), whether the browser and Snapchat page responded, how many people are selected, and recent activity. Start, Stop and Restart controls exist; stopping or restarting can cause missed activity.

### People

- Give a person a nickname (kept on this Mac), or turn on finding for 10 minutes, 1 hour or 24 hours to list conversations the app sees.
- You can select up to **10 people**. Each action can run for everyone you watch or for one person.
- A notification that matches more than one watched person is ambiguous and does not trigger an action.
- A person you add by conversation signal appears in the list and the Overview straight away, as "Unnamed person N" (or the optional name you typed), marked as not seen yet. A real name only appears after activity from that conversation is seen while finding people is on; the app never makes up a name.
- In **Advanced** mode, People also has **Add UUID candidate…** for entering a conversation signal by hand. A UUID is a conversation signal, not proof of who someone is.
- **Forget** and **Forget all** delete saved names and observations.

## Settings

Changes are reviewed and then **applied**. Applying checks the configuration, keeps a private backup, restarts the watcher (activity can be missed meanwhile) and rolls back if it fails. If the file changed elsewhere, the app asks you to reload instead of overwriting it. The settings file is saved readable only by your user.

- **Watched people** and **Actions** (see below).
- **Automatic actions:** this is what lets the app run your actions for real when matching activity is detected. It is on once you add and turn on an action, and off if you skipped it. There is no test or "dry run" mode.
- **Activity to watch:** Chat, Snap, Calling, Missed call.
- **Advanced only:** cooldown (default 30 seconds, shared by all actions) and timeout (default 30 seconds, which each action can override), and the gap threshold (default 120 seconds).
- **Remove Snapchat Notify data:** see [Uninstall](#uninstall).

Older configurations may still hold a test-mode switch, which the app no longer shows. An older single Shortcut and/or script is shown as ordinary actions for everyone you watch and keeps working exactly as before until you change the actions. Once you save a change to the actions, the older fields are replaced by the new list.

## Actions

**Actions** are the things that run when matching activity is detected: each is an Apple Shortcut or a script file on this Mac. You can add up to 10. For each one you choose a name, what to run, who it runs for (everyone you watch, or one saved person), which activity types trigger it (or follow the main list), which details it receives, and, in Advanced, its own time limit. Every matching action runs for an event.

- **Apple Shortcut.** Choose it from a list the app reads from the Shortcuts app. If the list cannot be read, type its exact name. Shortcut names are not written to logs, review text or exported settings.
- **Script.** Choose a script file on this Mac (click **Add script**). It is run directly, with no shell and no arguments, so nothing from Snapchat is ever placed in a command line. It must be a regular file that you own (or root owns), marked as runnable, that other users cannot change, in a folder others cannot change. If it fails that check, the action is skipped and recorded as a failure instead of running. Scripts get only a few settings as environment variables (`SNAP_EVENT_TYPE`, `SNAP_OBSERVED_AT`, `SNAP_IS_TARGET`, `SNAP_NONCE`, plus `PATH`, `HOME`, `TMPDIR`), no standard input, and the sender name as `SNAP_SENDER` only if you turn that on. Script paths are never written to logs, review text or exported settings. Your script runs with your own permissions, so only use scripts you trust.
- Each action has its own time limit (default: the main timeout), and an action is skipped if it is still running for the same person. The cooldown is shared.

Choose a Shortcut from a list the app reads from the Shortcuts app. If the list cannot be read, type its exact name. Shortcut names are not written to logs or exported settings.

- The app cannot verify that a Shortcut or script will run, and there is no test button. Try it yourself first.
- A Shortcut that needs approval or interaction may not complete unattended.
- **Shortcut input is off by default, per action.** You can send the sender name (the title Snapchat showed, which may be missing), the type of activity and the time, as JSON text. In Shortcuts, add *Get Dictionary from Input*, then *Get Dictionary Value* with the keys `sender`, `activity` or `time`. Message text is never included. What your Shortcut does with the input is up to you.

## Activity history

Each detection is recorded locally with its type, time, whether it matched a selected person and whether a Shortcut was run. Message text is not part of normal history. In Advanced, **Activity** lists recent entries. History is kept for 30 days by default. A separate event log is not governed by that retention and can contain identifiers, so keep it private. Gaps, the periods when monitoring could not see Snapchat, are recorded as well; their start times are approximate.

## Status, gaps and limits

- **Healthy** means the browser responded and the Snapchat page recently reported connected. It does not mean you are signed in or that notifications will be delivered.
- **Gap:** a period when the watcher could not see the Snapchat page. Activity in a gap is not recovered.
- **Sleep, shutdown, logout:** nothing runs. Monitoring resumes after wake or login, and the time away counts as a gap.
- **Chrome or watcher restarts:** the services are set to restart if they exit, after a short delay. Restarts can cause a gap.
- **Session expiry or Snapchat changes:** if Snapchat signs you out or changes its web app, detection can stop without the app knowing. Open Snapchat Web from the app to check.
- **Chrome "Aw, Snap! Error code: 5":** this appeared on a fresh virtual machine. A mitigation was added (waiting for the page to finish loading before attaching) and one later run succeeded, which is not proof it cannot recur. If it appears, reload the page or restart monitoring.

## Where files live

The app's own files are under:

```
~/Library/Application Support/SnapchatNotify/
```

This holds the bundled runtime, helper, configuration, history and contact databases, logs, backups and the separate Chrome profile (`chrome-profile`). The app does not create folders in your home folder, Desktop or Documents.

**Items outside that folder (documented exceptions)**

| Item | Why |
| --- | --- |
| `~/Library/LaunchAgents/com.snapchat-notify.chrome.plist` and `com.snapchat-notify.watcher.plist` | macOS only runs per-user background services from this location. macOS may list them in its login item or background item settings. |
| App preferences (`com.snapchat-notify.app`), such as interface mode | Standard macOS app preferences. Cleared by **Remove Snapchat Notify data**. |
| Short-lived files in the macOS temporary folder | Used briefly while running commands and deleted afterwards; a crash could leave one behind. |
| Chrome and macOS caches and system records | These can exist outside the app folder. The app does not manage or delete them, and where they live has not been audited. |
| Your Apple Shortcuts | They belong to the Shortcuts app. |
| Older setups only: an older project folder and `~/SnapChrome` | Left in place; the app never deletes them. |
| A settings export file | Created only where you choose to save it. |

## Privacy and security

- **What is read.** A small hook in the private Chrome reads each notification's title and body and passes them to the watcher on this Mac. The title is used to match people; the body is used to tell chats from Snaps and calls. Nothing about your Snapchat activity is sent to us or anyone else by the app. The one connection the app makes itself is the update check to GitHub (see Updates below).
- **What is stored.** Normal history keeps type, time and match information, not message text. A raw capture mode exists only in the command-line tool; the app never turns it on. Finding people stores observed names and conversation signals locally; it is off by default and unselected entries expire.
- **Debugging port.** The private Chrome exposes Chrome's debugging interface on `127.0.0.1:9222`, reachable only from this Mac. Any program running as your user could use it to control that browser profile, including its Snapchat session. Use the app only on a Mac you trust.
- **Permissions.** The app does not ask you to grant broad macOS permissions. Shortcuts are run through Apple's `shortcuts` tool.
- **No telemetry.** No analytics, tracking or crash reporting is added.
- **Updates.** The app uses Sparkle to look for a newer version at `github.com/masong1056/snapchat-notify/releases`. An update check is a normal web request to GitHub, so GitHub and your network can see your IP address and the app and Sparkle version in the request; the app does not send a system profile (`SUSendProfileInfo` is off) and no names, settings or activity. You can turn automatic checks off in Settings. The app never installs without asking. Each update archive must carry a valid EdDSA signature matching the public key built into the app (`SUPublicEDKey`), and the app's SwiftPM-pinned Sparkle version is recorded in `app/Package.resolved`. This is separate from Apple code signing, which is still ad-hoc.
- **Sharing output.** Exported settings and copied diagnostics leave out names, IDs, Shortcut names and notification text. Still read anything before you share it, and do not share configuration files, databases or logs.
- **Signing.** The app is ad-hoc signed, not notarized and without the hardened runtime. The build downloads a pinned Node release and checks its SHA-256.

## Uninstall

At the bottom of **Settings**, **Remove Snapchat Notify data** (managed installs only) stops monitoring and deletes the app's own files, people, history, logs, backups and its separate Chrome profile, and clears its preferences. You are signed out of Snapchat in that browser. It first offers to export basic switches and timing (not names, IDs or Shortcut names, and not a full backup) and asks for confirmation with a short wait.

It **leaves** the app itself (move it to the Trash yourself), your Shortcuts, regular Chrome, caches, and any older setup including `~/SnapChrome`, which you must review by hand. An older setup left behind can block a new setup. If removal is interrupted, the app offers to resume it.

## Troubleshooting

- **Healthy but no activity:** open Snapchat Web from the app, confirm you are signed in and that Snapchat notifications work in that browser, then test with a cooperating contact.
- **Not running:** the services need a logged-in desktop session. Use Start in the app or menu bar.
- **Setup or update interrupted:** use the recovery action offered; do not start a second watcher.
- **Person not listed while finding:** make sure finding is still on and have them send something. Finding can miss notifications.
- **Settings will not apply:** read the message. The app refuses stale or unverifiable configuration rather than overwriting it.
- **macOS notice about "node" modifying apps:** seen on a fresh VM with an earlier build and not seen again after a later change; it was not investigated further. Never grant broad access to dismiss it.

## Build and development

Requires macOS 15+, Xcode 26 or later (for the Icon Composer app icon) and network access to fetch the pinned Node release.

```sh
sh app/build-app.sh
```

This builds a universal app, bundles the Node runtime and helper with a hash manifest, ad-hoc signs it and writes `app/build/Snapchat Notify.zip`. To package the distributable disk image (needs `python3` and network access for a hash-pinned build-time tool, no account or secrets):

```sh
sh app/make-dmg.sh
```

This writes `app/build/Snapchat-Notify-<version>.dmg` and a `.sha256` file, then mounts the image to check its contents and that the app inside still passes `codesign --verify`. See [`docs/RELEASING.md`](docs/RELEASING.md) for releases and the (disabled) notarization path. Run the tests with:

```sh
swift test --package-path app --disable-swift-testing
node --test helper/tests/*.test.js
```

To cover Intel, repeat both under Rosetta with `arch -x86_64` and an x86_64 `node` on `PATH`. Do not run the Node tests while a build is running; they share a Node cache. Layout: `app/` (SwiftUI app and `SnapCore`), `helper/` (Node watcher and CLI), `extension/` (older optional Chrome extension), `docs/` (guides and technical notes; see [Other documents](#other-documents)).

## Testing status

**Verified:** automated Swift and Node tests pass on Apple Silicon and under Intel (Rosetta); the universal build and ad-hoc signature verify; the maintainer reports that testing on a clean macOS 15 virtual machine and on an Intel MacBook Pro passed.

**Not verified:** long-term reliability of detection, behaviour over weeks of uptime, Snapchat changing its web app, every sleep/wake and network-loss combination, the Shortcut input flow end to end, and other macOS versions. Notarization is not covered. Updating from one build to a higher build through Sparkle was tested once on Apple Silicon against a local test feed and a throwaway key (the update was downloaded, installed on quit and the result verified). Not verified: a real download from GitHub, the update dialog when clicked by a person, Gatekeeper behaviour for updated copies, Intel hardware, and the release workflow with the signing secret (see [`docs/RELEASING.md`](docs/RELEASING.md)).

## Other documents

Each guide below is kept current with this README; the README is the entry point and holds the main statement of what the app does and its limits.

| Document | Read it for |
| --- | --- |
| [`docs/USER-GUIDE.md`](docs/USER-GUIDE.md) | Task-by-task use: setup, People, Settings, Shortcuts, updating, uninstall. |
| [`docs/PRIVACY.md`](docs/PRIVACY.md) | What is read and stored, retention, the security posture and accepted risks. |
| [`docs/TROUBLESHOOTING.md`](docs/TROUBLESHOOTING.md) | Symptom-based fixes, including Gatekeeper, Chrome error 5 and leftovers blocking setup. |
| [`docs/TRANSFER.md`](docs/TRANSFER.md) | Moving to another Mac or starting over; the older command-line transfer is kept as legacy. |
| [`docs/REFERENCE.md`](docs/REFERENCE.md) | Technical reference: managed install, runtime updates, profile switch, Phase 3 security changes, and the command-line watcher. |
| [`docs/RELEASING.md`](docs/RELEASING.md) | Building the DMG, the tag-driven release workflow, and the disabled notarization path. |
| [`docs/REMOTE.md`](docs/REMOTE.md) | The optional Remote gateway preview (off by default): what it sends, security design and manual test steps. |
| [`docs/FEASIBILITY.md`](docs/FEASIBILITY.md) | Historical record of the original proof-of-concept observations. |
| [`RESEARCH.md`](RESEARCH.md) | Historical desk research that preceded the project. |
| [`CHANGELOG.md`](CHANGELOG.md) | What changed. |

Where an older guide disagrees with this README, the README is current; please report the mismatch.

## License

Snapchat Notify is released under the [MIT License](LICENSE). The app bundles an unmodified Node.js runtime, which has its own license; it is included in the app as `NODE-LICENSE`. Google Chrome is not bundled; the app uses the copy you installed. Snapchat is a trademark of Snap Inc.; this project is unofficial and not affiliated with or endorsed by Snap Inc.
