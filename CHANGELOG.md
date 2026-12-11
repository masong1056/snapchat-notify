# Changelog

## 1.3.5

- **Version 1.3.5 (build 10), a coordinated release of Snapchat Notify and Snapchat Notify Remote for macOS.** Snapchat Notify now shows a **Finalizing update** screen while it applies its new background helper after an app update. Snapchat Notify Remote has no changes; its version just moves with the pair.

- **Windows and Linux: coming later (not available yet).** Snapchat Notify Remote is available for macOS only for now. No date is promised.

- **Finalizing update screen:** when a new build starts and the automatic helper update is actually needed (same conditions as before: an existing, healthy managed setup, the bundled helper differs from the installed one, not already attempted), the whole window is replaced by a screen with a progress bar until the update is done. Nothing else in the app can be used meanwhile (the menu's monitoring controls and keyboard shortcuts are locked; Quit still works). No screen appears when the helper already matches. The bar is driven by the real stages of the existing update (checking, preparing the new helper, pausing monitoring, backing up history, installing, restarting, verifying) and it only reaches 100% after the health check passes. The share of the bar given to each stage is a fixed estimate of how long it usually takes, so the speed is not perfectly even; inside a stage the position comes from real counts (bytes copied, files backed up, health checks made). It never moves backwards. If the update fails the previous helper is restored (the existing rollback), the screen explains what happened and offers **Continue**. After 10 minutes the screen also offers **Continue** even if the update is still running; the update is not cancelled and its result still shows in the Overview and in Diagnostics. If monitoring is not ready the screen waits up to 90 seconds, then explains the update was postponed and offers **Continue**; the normal background check tries again. The once-per-helper attempt rule and the **Automatic helper update:** Diagnostics line are unchanged.
- **Docs:** the user guide, reference and troubleshooting describe the screen.

## 1.3.4

- **Version 1.3.4 (build 9), a coordinated release of Snapchat Notify and Snapchat Notify Remote for macOS.** Snapchat Notify Remote has no changes; its version just moves with the pair.

- **Windows and Linux: coming later (not available yet).** Snapchat Notify Remote is available for macOS only for now. No date is promised.

- **Automatic helper update: you can now see why it did or did not run.** Advanced > Diagnostics has an **Automatic helper update:** line with the last decision in plain words (up to date, waiting and why, skipped, failed, updated). It holds no paths, names or secrets and is kept in memory only. Every refusal reason is reported, including the setup states the app was already waiting on. The check now also runs at the same priority as the manual **Preview runtime update…**: its health probe waits on another task, and at the lower priority it used before it may have been starved on a busy older Mac and left waiting. That is a suspected cause, not a confirmed one. The update path itself is unchanged. Note that 1.3.2 and 1.3.3 ship an identical helper, so an install whose helper was already updated by hand for 1.3.2 correctly has nothing to apply in 1.3.3.
- **Docs:** a troubleshooting entry explains how to read that line.

## 1.3.3

- **Version 1.3.3 (build 8), a coordinated release of Snapchat Notify and Snapchat Notify Remote for macOS.** Snapchat Notify now updates its own background helper after an app update, so the manual runtime update is no longer needed in the normal case. Snapchat Notify Remote has no changes; its version just moves with the pair. Because this build is the first to do it, it applies its bundled helper the first time it runs; older builds do not.

- **Windows and Linux: coming later (not available yet).** Snapchat Notify Remote is available for macOS only for now. No date is promised.

- **Automatic runtime update:** the first time a new build runs and the bundled helper differs from the installed one, the app applies it by itself through the same safe path as **Preview runtime update…** (private backup, validation, swap, restart of the two agents, health check, rollback if the new helper does not start or fails its check). It only runs for an existing, healthy managed setup, never during first setup, a profile switch, a migration or an unfinished update, never from an older app build than one that already handled the install, and does nothing when the versions match. Settings, sign-in, the Chrome profile and Keychain items are not touched. The Overview shows "Updated background helper to <version>". It makes at most one attempt per bundled helper, recorded before it starts, so a failing update cannot loop; after a failed attempt and rollback it stops, shows a notice, and **Preview runtime update…** stays available to retry. Monitoring stops briefly while it runs. The separate Remote gateway still needs **Restart Remote** to pick up new helper code.
- **Docs:** the user guide, reference, README, in-app Help, Remote guide and release notes no longer say that nothing updates the helper automatically.

## 1.3.2

- **Version 1.3.2 (build 7), a coordinated release of Snapchat Notify and Snapchat Notify Remote for macOS.** Snapchat Notify now recovers by itself when the Snapchat tab in its private Chrome keeps crashing with "Aw, Snap! Error code: 5". Snapchat Notify Remote has no changes; its version just moves with the pair. **Snapchat Notify needs a runtime update** after installing (the helper changed); the app offers it under Advanced ▸ Diagnostics.

- **Windows and Linux: coming later (not available yet).** Snapchat Notify Remote is available for macOS only for now. No date is promised.

- **Automatic recovery from Chrome "Error code 5":** the watcher notices when the Snapchat tab crashes and reloads it once. If it crashes again within ten minutes it stops the private Chrome, moves Chrome's cache folders (Service Worker, GPUCache, Code Cache, Cache, GrShaderCache, ShaderCache) into a timestamped backup folder inside the app's data folder, and starts Chrome again. Nothing is deleted, and cookies, Local Storage and your sign-in are never touched. It runs at most once per 30 minutes and three times a day, and only for the app's own Chrome profile once the Chrome service is verified as the app's. The Overview shows "Snapchat tab crashed (Error 5) - recovered", or says when recovery did not complete or is paused. Activity health records show the crash and the result.
- **Clear browser cache:** Advanced ▸ Diagnostics has a new **Clear browser cache…** action that does the same move by hand (stops monitoring, moves the folders to a backup, starts monitoring again). It works without a runtime update.
- **Troubleshooting:** [`docs/TROUBLESHOOTING.md`](docs/TROUBLESHOOTING.md) now explains Chrome's "Error code 5" and keeps it separate from the generic error 5 that macOS can show on first launch.

## 1.3.1

- **Version 1.3.1 (build 6), a coordinated release of Snapchat Notify and Snapchat Notify Remote for macOS.** Snapchat Notify gets a redesigned Settings page and Snapchat Notify Remote now keeps its device key in the Keychain (both below). **No runtime update is needed**; the helper did not change.

- **Windows and Linux: coming later (not available yet).** Snapchat Notify Remote is available for macOS only for now. No date is promised.

- **License holder:** the copyright line in the `LICENSE` file now reads "Mason Geetings". The MIT terms are unchanged.
- **Settings redesign:** the whole Settings page now matches the Updates and Remove-data cards: dark rounded cards with a yellow icon plate for Your setup, Watched people, Actions, Activity to watch, Monitoring alerts (Advanced), Updates and Remove data. Switches, text boxes, pop-up menus and buttons use the app's colours, and each action and person sits in its own raised panel. The Review changes window uses the same style. Looks only: every setting, check and confirmation works exactly as before, and no runtime update is needed.
- **Remote device key now lives in the Keychain:** Snapchat Notify Remote stores each device's private key in your macOS login Keychain (not synced to iCloud) instead of a private file. An existing key file is moved in the first time the app's core runs: it is saved, read back and checked, and only then overwritten and deleted, so your pairing keeps working. If the Keychain can't be used, the old file keeps working with a notice and the key is never regenerated or silently stored elsewhere. Forget removes the Keychain item. The pairing protocol, gateway and certificate pinning are unchanged. This affects the Remote app only; no runtime update is needed for Snapchat Notify.

## 1.3.0

- **Version 1.3.0 (build 5), a coordinated release of Snapchat Notify and Snapchat Notify Remote for macOS.** The main change is that Snapchat Notify can now run several actions, Shortcuts or scripts, per person (below). Snapchat Notify Remote has no new features in this release; its version just moves with the pair. **Snapchat Notify needs a runtime update** after installing (the helper changed); the app offers it.

- **Windows and Linux: coming later (not available yet).** Snapchat Notify Remote is available for macOS only for now. No date is promised.

- **Multiple actions, and scripts are back:** Settings now has an **Actions** list. Each action is an Apple Shortcut or a script on this Mac (up to 10), with its own name, person (everyone you watch or one saved person), activity types, input details and, in Advanced, time limit, mirroring the commands in Snapchat Notify Remote. Every matching action runs, so one person can trigger several. An older single Shortcut and/or script is shown as ordinary actions and keeps working exactly as before until you change the actions. Scripts run directly (no shell, no arguments) with a small fixed environment (`SNAP_SENDER` only if you opt in), and are refused, and recorded as a failure, unless you own them, they are runnable and others cannot change them or their folder. Shortcut names and script paths stay out of logs, review text and exported settings. The cooldown stays shared per person and activity; Activity shows the kind (Shortcut or Script) but not which action. **Needs a runtime update** to reach an existing install (the helper changed); until then an old helper rejects a config with actions and the app says so. See [`docs/USER-GUIDE.md`](docs/USER-GUIDE.md) and [`docs/REFERENCE.md`](docs/REFERENCE.md).
- **Local test build without Xcode:** `SNAP_BUILD_ARCH=arm64` or `x86_64 sh app/build-app.sh` builds a single-architecture app under `app/build/local-test-<arch>/` using only the Command Line Tools. For local testing only; releases stay universal.

## 1.2.1

- **Version 1.2.1 (build 4), a coordinated release of Snapchat Notify and Snapchat Notify Remote for macOS.** It replaces the unreleased 1.2.0 draft and carries everything in the entries below plus everything in 1.2.0. The GitHub release page now also says that Windows and Linux are coming later.

- **Windows and Linux: coming later (not available yet).** Snapchat Notify Remote is available for macOS only for now. No date is promised.

- **Snapchat Notify Remote has its own icon and a polished DMG:** The Remote app now uses its own Icon Composer icon (`remote-app/AppIcon.icon`, compiled the same way as the Snapchat Notify icon) and the same icon on the disk image. The Remote DMG now opens to the same yellow window as the Snapchat Notify one, with plates, an arrow and an Applications link, built with the same hash-pinned tool and the same checks. No change to the Snapchat Notify DMG or to how the Remote app works.

- **Remote labels now come from People nicknames:** The label devices see for a person is now simply the nickname you gave them on the People page, read fresh for each event, so renaming someone changes it at once. It is never the Snapchat name or the person's id, and a person with no nickname is sent with no label (devices still get the anonymous target id). The separate `remote label` step is retired: the command and the Remote Devices page's label box are gone or harmless, and any label saved earlier is ignored. The Remote Devices page now shows what each person is sent as. The Remote app is unchanged. **Needs a runtime update** to reach an existing install (the helper changed); the page change ships with the next app build. See [`docs/REMOTE.md`](docs/REMOTE.md).

## 1.2.0

- **Version 1.2.0 (build 3), a coordinated release:** Snapchat Notify and the new Snapchat Notify Remote for macOS share this one version number and one tag (`v1.2.0`). The release now attaches two DMGs, `Snapchat-Notify-1.2.0.dmg` and `Snapchat-Notify-Remote-1.2.0.dmg`, each with its `.sha256`, plus one update feed per app (`appcast.xml` for Snapchat Notify, `appcast-remote.xml` for Remote, each signed with its own key). The release workflow builds both apps first and creates the release only after both succeed; it refuses a tag whose version differs from either app, and refuses to release the Remote app while its update key is still the placeholder. **Needs a runtime update** to reach an existing install (new `snapshot` and `pair-cancel` remote commands, `remote disable` clears the pairing code). Remote stays off by default.

- **Windows and Linux: coming later (not available in 1.2.0).** Snapchat Notify Remote is available for macOS only for now. No date is promised.

- **Remote gateway (preview, server side only, off by default):** New helper files (`helper/remote-*.js`) add an optional gateway that, once you turn it on, tells your own paired devices on your Tailscale network when a confirmed person has chat, snap, call or missed-call activity. It listens only on the Tailscale address (never Funnel), uses HTTPS with a pinned self-signed certificate, per-device Ed25519 keys, a one-time pairing code plus your approval, and Forget Device. It never sends the Snapchat name, the person's id, message text or any command. Detection, history and Shortcuts are unchanged and a Remote failure cannot affect them. The Remote Devices page (next entry) manages it from the app; client apps are separate. **Needs a runtime update** to reach an existing install. See [`docs/REMOTE.md`](docs/REMOTE.md).

- **Remote Devices page (Advanced mode, Remote off by default):** A new sidebar page (⌘6) turns the Remote gateway on or off, shows its status, address and certificate fingerprint, creates a one-time pairing code with a countdown, lists devices waiting for approval (Approve or Deny), lists paired devices (Forget, Forget all) and lets you set the label sent for each person. A "Restart Remote" button reloads the gateway after a runtime update. Uninstalling app data now also stops and removes the Remote agent. The helper gained two commands, `remote snapshot` and `remote pair-cancel`, so **a runtime update is needed** for the page to work on an installed copy; on an old runtime it says so. Detection, history and Shortcuts are unchanged. See [`docs/REMOTE.md`](docs/REMOTE.md).

- **Remote client core (Go):** New `remote-client/` folder: a cross-platform, standard-library-only Go engine that pairs with the Remote gateway (pinned certificate, device key, pairing code plus owner approval), listens over a signed event stream with reconnect and backoff, and runs only commands you configured locally (timeouts, cooldown, limits, no server-sent command text). Includes a small CLI and a live test against the real Node gateway on loopback. Also adds `remote-client/spikes/` proving Apple's TLS stack accepts the gateway's hand-built certificate when pinned. No Swift app, helper or release change; no runtime update needed. See [`remote-client/README.md`](remote-client/README.md).

- **Snapchat Notify Remote for macOS (separate app):** New `remote-app/` folder: a SwiftUI app (own bundle id, own update feed, own DMG) that wraps the Go listener core. A guided setup (Tailscale check, server address, typed fingerprint, one-time code, owner approval, choose what to run), then Status, Commands (Shortcut, program or shell line; Test, enable, remove), Activity and Settings pages, a menu-bar item, and an opt-in per-user background listener (a LaunchAgent that is only ever rewritten or removed if this app wrote it). The Go core now writes a private `state.json` and `status --json` lists person labels. Sparkle is wired with the Remote app's own feed (`appcast-remote.xml`) and stays switched off until a real Remote public key replaces the placeholder in `remote-app/Info.plist`. No icon is used. The Snapchat Notify app, helper, release workflow and Sparkle keys are unchanged. See [`remote-app/README.md`](remote-app/README.md).

- **Remote:** `remote disable` now also cancels any active pairing code (it used to leave "Pairing code active: yes"). Helper change; needs a runtime update.

- **Docs:** `docs/RELEASING.md` now warns never to delete `appcast.xml` or the update zip from a published release, and explains how to restore them. Docs only; no app change.

## 1.1.0

- **Version 1.1.0 (build 2):** First release with the built-in updater, so installed 1.0.0 copies need one manual install of this version. The Sparkle update window now shows this CHANGELOG section as the release notes: `app/make-appcast.sh` embeds the section for the app version (Markdown, escaped safely) in `appcast.xml`, and the new `app/changelog-section.sh` extracts it. The build and the release workflow stop with a clear message if the version has no non-empty section here. Helper unchanged; no runtime update needed.

- **Test data:** Replaced a test UUID that looked like a real ID with an obviously fake one (`55555555-…`) across the Swift and Node tests. Tests only; the app and helper are unchanged. Older commits still contain the old value (history is not rewritten).

- **Chrome updated while running:** When Chrome updates itself on disk while the private Chrome is still running, the app now says so ("Restart Chrome, then try again") instead of the generic "not the expected Chrome executable" error. The runtime update's first health check tolerates that one case because the update restarts Chrome and verifies the new process strictly afterwards; every other check is unchanged and an executable that is not Chrome, or has another profile, is still refused. Swift app only: the helper is unchanged, so no runtime update is needed.

- **DMG plate check:** `app/make-dmg.sh` now also runs the new `app/dmg/check-background.swift`, which samples the 1x and 2x images and fails the build if the white plates behind the icons, the yellow arrow or the backdrop are missing. It also confirms the background inside the finished image is byte-identical to the one built. The app and helper are unchanged.

- **Sparkle updates:** The app can now update itself. It adds a "Check for Updates…" menu item and a Settings ▸ Updates card (automatic checks on by default; the app always asks before installing). Updates come from an `appcast.xml` attached to each GitHub Release, verified with an EdDSA signature (public key in `Info.plist`). `app/build-app.sh` embeds `Sparkle.framework` and signs its nested code inside-out. New `app/make-appcast.sh` and release workflow steps build and attach the signed `Snapchat-Notify-<version>.zip` and `appcast.xml` when the `SPARKLE_ED_PRIVATE_KEY` secret exists, and skip them clearly otherwise. Version 1.0.0 has no updater, so the first release with it must be a new version (1.1.0, build number 2 or higher). Helper unchanged; no runtime update needed.

## 1.0.0

- **Version 1.0.0:** The app version is now `1.0.0` (was `1.0`) so the release tag `v1.0.0` matches `app/Info.plist`, which the release workflow requires. This is the first tagged release. The DMG is now named `Snapchat-Notify-1.0.0.dmg`.
- **DMG polish:** Pinned `dmgbuild` 1.6.7, which no longer writes the background bookmark that newer Finder versions can ignore (the likely cause of the plain, background-less DMG window). Redesigned the DMG background in the app's yellow look with a clear drag cue and re-centred icons, and made the script check that the Retina image is 144 dpi. The app and helper are unchanged.

- **Release prep:** Added `app/make-dmg.sh` to build a styled, universal-app DMG with a SHA-256 file; an MIT `LICENSE`; a tag-driven GitHub Actions release workflow (ad-hoc signed by default); and an optional, disabled-by-default notarization path (`SIGN_IDENTITY` in `app/build-app.sh`, `NOTARIZE=1` in the DMG script). Added `docs/RELEASING.md`. The app and helper are unchanged.
- **Help link fix:** The in-app Help no longer says the README "isn't published online"; it points to the README, the `docs/` guides and the GitHub repository. Legacy transfer steps no longer reference the merged feature branch.
- **Guides refresh:** Rewrote the guides in `docs/` (user guide, privacy, troubleshooting, transfer, reference) to match the current app, marked the feasibility note and the original research as historical, and linked every guide from the README.
- **Docs and Help:** Rewrote the README as the single guide, added an in-app Help window (Help menu), and marked the older guides in `docs/` as superseded (superseded notices since replaced by the guides refresh).
- **People fix:** A person added by conversation signal (Advanced) now appears in People and the Overview before any name has been observed, with a neutral label.

- **Stage 4:** Clarified guides and safe transfer limits; added About information, app icon, keyboard navigation, and clearer screen states.
- **Stage 3:** Added optional managed runtime migration and recoverable updates, local contact naming and opt-in discovery, and Simple/Advanced presentation.
- **Earlier:** Added the experimental Chrome notification watcher, local history, automation, and user LaunchAgents.
