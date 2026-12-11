# Troubleshooting

Symptom-based help. Start with the [README](../README.md) for what the app can and cannot do; see also the [user guide](USER-GUIDE.md), [privacy](PRIVACY.md) and [technical reference](REFERENCE.md). Where a fix is a known mitigation rather than a proven cure, it says so.

## Healthy, but no activity arrives

A healthy status only means the private Chrome responded and the Snapchat page recently reported connected. It does not verify that you are signed in or that Snapchat delivers notifications.

1. Open Snapchat Web **from the app** (Overview or Settings) and confirm you are signed in. If Snapchat signed you out, sign in again; detection can stop without the app knowing.
2. Check that Snapchat's own notifications work in that browser window.
3. Test with a cooperating contact, with the right person selected in **People**. Confirm Chat, Snap, Calling or Missed call is ticked in **Settings**.
4. Remember the limits: activity in a gap, while the Mac sleeps or while the window is signed out is not recovered.

## Services not running

The two background services (Chrome and the watcher) need your logged-in desktop session; an SSH login alone is not enough. Use **Start** in the app or menu bar after login. If macOS lists them in its login or background item settings, that is expected. Ownership or changed-file errors must be resolved, not bypassed; the app refuses to act on files whose ownership it cannot verify.

## The background helper did not update by itself after an app update

From version 1.3.3 the app applies its bundled helper (runtime) on the first launch of a new build. Open **Advanced > Diagnostics**: the line **Automatic helper update:** says in plain words what the last check decided (no paths or names). **Up to date** means the helper already matches this app's; some releases ship an identical helper, so there was nothing to apply (1.3.2 and 1.3.3 are identical). **Waiting:** means a safe condition is not met yet (monitoring not healthy, setup or a profile switch unfinished, an earlier update needing recovery); the app checks again about once a minute while it is open. **Skipped:** means it was already tried once for this helper, or a newer app build handled the install; it is not retried by itself. If it keeps saying Waiting, or says Skipped or Failed, use **Preview runtime update…** (it states its own refusal reason). The line resets each time the app starts and does not survive quitting, so read it before quitting.

From version 1.3.3 a full-window **Finalizing update** screen appears while that update runs and nothing else in the app can be used until it ends. Leave the app open; it normally takes under a minute. If it says the update did not complete, the previous helper was restored and monitoring keeps working: choose **Continue**, then read the Diagnostics line and use **Preview runtime update…** to retry. **Continue** also appears after 10 minutes if the update is still running. Quit always works. A failed update names the step and a short reason, for example "It stopped while stopping agents: launchd refused to stop an agent (launchctl exit code 5, 4 tries)" (also shown in the Diagnostics line); no paths or names are included. Read it like this: **launchd refused … exit code N** means macOS answered "no" to stopping a background agent every time (the update waited for the agents to settle first and asked four times, so please send the exact line); **launchd accepted … but it stayed loaded** means it said yes but the agent did not go away; **a system command timed out** means a macOS command took too long (a slow Mac or virtual machine can need up to a minute for Chrome to quit, which the app waits for); **the launch service or agent ownership could not be confirmed** means a safety check (not launchd itself) stopped it. The automatic restore is retried up to three times before the app asks for **Recover runtime update**.

## Setup, update, move, profile switch or removal was interrupted

Use the recovery action the app offers (for example **Recover runtime update**, **Recover migration**, **Recover profile switch**, or resuming removal). Keep the retained backups and **do not start a second watcher meanwhile**. If recovery fails, copy only the sanitized diagnostic and preserve all files; do not overwrite changed LaunchAgent files. For an interrupted first setup, the app offers to continue and keeps what it already created.

## An older setup blocks a fresh setup

The app inspects the machine before offering setup and **fails closed**: it looks for its own folder, its two LaunchAgent files and older leftovers (an older project folder and `~/SnapChrome`). If it finds a complete earlier setup it reuses it; if what it finds is incomplete or unclear, it changes nothing and does not start a second setup. **Remove Snapchat Notify data** deliberately leaves older setups alone, so they must be reviewed by hand. See [Existing setups](../README.md#existing-setups). Do not delete anything you still need, and note that removing `~/SnapChrome` signs that browser out of Snapchat.

## Gatekeeper blocks the app, or the first launch fails

The app is ad-hoc signed and not notarized. On macOS 15, use **System Settings ▸ Privacy & Security ▸ Open Anyway** for the app; Apple documents that the older right-click ▸ Open route is no longer available for this. A generic **error 5** on the very first launch can occur; try again after approving it. Approve only a copy you built or trust. See [Install and first launch](../README.md#install-and-first-launch).

## Chrome shows "Aw, Snap! Error code: 5"

This is **Chrome's** "Aw, Snap!" page: the Snapchat tab in the app's private Chrome crashed (its renderer process died). It is not the same as the generic **error 5** that macOS can show on the very first launch of the app (see [the Gatekeeper entry](#gatekeeper-blocks-the-app-or-the-first-launch-fails) above), which has nothing to do with Chrome.

What was seen: on one Intel Mac with 16 GB the tab crashed again and again, even after reload, a new tab and **Restart**, while your normal Chrome was fine. The crashes stopped after the private Chrome's browser cache folders were moved aside. The root cause is not established; stale cached data in the private profile is the working explanation. A mitigation (waiting for the page to finish loading before attaching) was also added earlier for a one-off crash on a fresh virtual machine.

**Automatic recovery (version 1.3.2 and later; it lives in the helper, so an install needs the [runtime update](USER-GUIDE.md#7-updating), which the app applies by itself from 1.3.3).** If the Snapchat tab crashes, the watcher reloads it once. If it crashes again within ten minutes, the watcher stops the private Chrome, moves these cache folders into a timestamped folder under `~/Library/Application Support/SnapchatNotify/cache-backups/` (`Service Worker`, `GPUCache`, `Code Cache`, `Cache`, `GrShaderCache`, `ShaderCache`), and starts Chrome again. Nothing is deleted, and cookies, Local Storage and your Snapchat sign-in are not touched, so you should stay signed in. Recovery runs at most once per 30 minutes and three times a day so it cannot loop. The Overview shows "Snapchat tab crashed (Error 5) - recovered", or says that recovery did not complete or is paused. It only works for the app's own managed Chrome profile and refuses if it cannot verify that the Chrome service belongs to the app.

**Manual.** In Advanced, open Diagnostics and choose **Clear browser cache…**. It stops monitoring, moves the same folders into a backup folder, and starts monitoring again. This also works on an install that has not had the runtime update.

Notes: the service worker is rebuilt the next time Snapchat Web loads, so the first notification after a recovery can take a moment to arrive. The backups can be large; once the tab is stable you can delete old folders in `cache-backups` yourself, the app never does. If recovery says it did not complete, choose **Restart**, then try **Clear browser cache…**. If the crashes continue, quit the app's Chrome and check that your Mac has free memory and disk space. Real crashes have only been reproduced on one Mac, so tell us if recovery does not help.

## macOS says "node" was prevented from modifying apps

Seen on a fresh virtual machine with an earlier build and not seen again after a later change; it was not investigated further, and the cause is not established. Never grant broad access to dismiss it, and do not follow advice to grant Full Disk Access or App Management for this app.

## A person is not listed while finding

Make sure finding is still on (the indicator and expiry are shown) and have them send something. Finding can miss notifications, and candidates are not verified identities. In Advanced ▸ Diagnostics, **Read discovery diagnostic** and **Copy discovery diagnostic** report categories, booleans and counts, not titles, UUIDs, tags or bodies. A person you added by UUID in Advanced appears as "Unnamed person N" until activity from that conversation is seen while finding is on.

## Settings will not apply

Read the displayed message. The app refuses stale or unverifiable configuration, and a settings file changed elsewhere, rather than overwrite it; reload and try again. Apply restarts the watcher and can miss activity. After a failed apply it attempts to roll back. If it reports that the backend does not understand the settings, an older installed runtime needs a [runtime update](USER-GUIDE.md#7-updating) (Advanced ▸ Diagnostics). You can copy the sanitized **Settings** diagnostic.

## "Chrome was updated on disk while it was running"

Chrome updates itself in the background. The copy still running then no longer matches the installed Chrome, so the app cannot confirm its identity and refuses to act on it (for example Open Snapchat Web). Choose **Restart** in Settings, which restarts the private Chrome, then try again. A **runtime update** is not blocked by this: it restarts Chrome itself and then checks the new Chrome strictly, as before. The identity check is not relaxed anywhere else, and anything that is not Chrome with the private profile is still refused. How a self-updated Chrome appears to macOS has not been confirmed on real hardware, so a different "not the expected Chrome executable" message means something else is on the debugging port.

## My Shortcut did not run

The app cannot verify that a Shortcut will run and has no test button. Check **Automatic actions** is on (it is on once a Shortcut is chosen), that the right Shortcut is chosen, that the person's activity type is enabled, and that the Shortcut works when run from the Shortcuts app. A Shortcut that needs approval or interaction may not complete unattended. Cooldown suppresses repeats per person and activity type. A notification matching more than one watched person is ambiguous and runs nothing.

## History is missing or has gaps

The SQLite history can be unavailable or have gaps; events may fall back to private JSONL files. History is kept 30 days by default. The [reference](REFERENCE.md) describes cautious preservation and import of the original JSONL; sanitized exports cannot be re-imported. Gaps are recorded with approximate start times.

## SQLite backup or WAL error during an update or move

A stopped WAL database may not open read-only if its sidecar files are missing. The app copies the stopped database and its sidecars to a private snapshot, verifies they are stable, and opens only the copy. Do not write to the source or copy a live database and WAL as a backup. If a backup fails, stop and preserve the original files for diagnosis.

## Sharing diagnostics

Share only reviewed, sanitized output. Never paste names, UUIDs, notification titles or bodies, configuration, databases or raw logs. Exports and **Copy diagnostic details** leave out names, IDs and Shortcut names, but read them first.
