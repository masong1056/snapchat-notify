# User guide

A task-by-task guide to using Snapchat Notify. The [README](../README.md) is the entry point and the source for what the app does, its requirements and its limits; this guide does not repeat them in full. The in-app **Help ▸ Snapchat Notify Help** is a shorter summary of the same things. Related: [privacy](PRIVACY.md), [troubleshooting](TROUBLESHOOTING.md), [moving to another Mac](TRANSFER.md), [technical reference](REFERENCE.md).

> **Limits, briefly.** Detection is best-effort and can miss activity. A healthy status does not prove you are signed in or that every activity was delivered. Nothing runs while the Mac sleeps, is shut down or logged out. Do not rely on it for anything important or safety-related. Details: [README](../README.md#status-gaps-and-limits).

## 1. Install and open the app

Follow [Install and first launch](../README.md#install-and-first-launch). Because the app is ad-hoc signed and not notarized, macOS 15 may block it the first time; the supported route is **System Settings ▸ Privacy & Security ▸ Open Anyway**. A generic "error 5" on the first launch can happen; try again after approving it. Only approve a copy you built or trust.

## 2. First-time setup

On a Mac with no earlier setup, the app shows a guided setup with four steps (the top says "Step N out of 4"):

1. **Welcome and review.** Read what will be created, then choose **Set up**.
2. **Sign in to Snapchat.** Choose **Open Snapchat**, sign in yourself in the new Chrome window, then choose **I signed in — check connection**. The check covers the browser connection only; it cannot confirm you are signed in.
3. **Choose someone to watch.** Choose **Find people**, ask the person to send something while it runs (up to 10 minutes), then pick them and confirm. You can continue without a person, but nothing is watched until you add one in People.
4. **Add a Shortcut (optional).** Pick one, or skip and add it later in Settings.

If setup is interrupted, the app offers to continue. If the app finds an earlier setup, it does not run the guided setup; see [Existing setups](../README.md#existing-setups). The README holds the full description of each step and of what the setup creates.

## 3. Everyday use

Closing the window does not stop monitoring: the two background services are separate from the window, and the menu bar bell icon gives quick access to status and controls. They run only in a logged-in desktop session.

- **Simple** (default) has **Overview**, **People** and **Settings**. **Advanced** adds **Activity** and **Diagnostics** and a few extra settings. Switch using the sidebar selector; it only changes what is shown and keeps unapplied edits.
- **Overview** shows a plain-language headline, whether the browser and Snapchat page responded, how many people are selected and recent activity. **Start**, **Stop**, **Restart** and **Open Snapchat Web** are here; stopping or restarting can miss activity. **Open Snapchat Web** only works when the app can verify that the browser is its own.
- Warnings and recovery notices stay visible in Simple. **Review in Advanced** opens the relevant screen.
- Keyboard: Command-R refresh; Command-Shift-S Simple; Command-Shift-A Advanced; Command-1 to 5 open Overview, People, Settings, Activity, Diagnostics.

## 4. People

Open **People**.

- **Nickname** a person, or choose **Find people** for 10 minutes, 1 hour or 24 hours to list conversations the app sees while it runs. Finding expires even if the app closes and can be stopped early. It can miss notifications.
- **Select** up to 10 people. Each action can run for everyone you watch or for one saved person. A notification that matches more than one watched person is ambiguous and does not run anything.
- Matching uses titles and conversation signals (UUID candidates). These are **not verified identities**, and group chats can be ambiguous.
- **Advanced only: Add UUID candidate…** lets you enter a conversation signal by hand. The person appears in the list and in the Overview right away as "Unnamed person N" (or the optional name you typed), marked as not seen yet. A real name only appears once activity from that conversation is seen while finding people is on; the app never invents one. This still goes through review and apply like any other change.
- **Forget** and **Forget all** delete saved names and observations. See [privacy](PRIVACY.md) for retention.

## 5. Settings

Changes are reviewed and then **applied**. Applying checks the configuration, keeps one private backup, restarts the watcher (activity can be missed meanwhile) and rolls back on failure. If the settings file changed elsewhere, the app asks you to reload rather than overwrite it.

- **Watched people** and **Actions**.
- **Automatic actions** is the switch that lets the app run your actions for real when matching activity is detected. It turns on when you add an action and stays off if you skipped it. There is no test or "dry run" mode in the app, so try your Shortcut or script first.
- **Activity to watch**: Chat, Snap, Calling, Missed call.
- **Advanced only**: cooldown (shared) and timeout (each action can set its own), and the gap threshold. Defaults are in the [README](../README.md#settings).
- **Remove Snapchat Notify data**: see [Uninstall](#8-uninstall).

Older setups can still carry a test-mode switch, which the app no longer shows. An older single Shortcut and/or script appears as ordinary actions for everyone and keeps working until you change the actions. Alerts for gaps still exist internally; they have no screen.

### Actions: Shortcuts and scripts

**Actions** are the things that run when matching activity is detected: each is an Apple Shortcut or a script file on this Mac. You can add up to 10. For each one you choose a name, what to run, who it runs for (everyone you watch, or one saved person), which activity types trigger it (or follow the main list), which details it receives, and, in Advanced, its own time limit. Every matching action runs for an event. Use **Add Shortcut** or **Add script**, then **Edit** to set it up; **Remove** deletes it. Turn an action off with its switch to keep it without running it. Up to 10 actions; two actions for the same person both run.

**Scripts.** Choose a script file on this Mac. It is run directly (no shell, no arguments), only if you own it, it is marked as runnable, and other users cannot change it or its folder; otherwise the action is skipped and shown as a failure in Activity. It gets only a few safe environment variables plus, if you opt in, the sender name as `SNAP_SENDER`. Message text is never included and script paths are never logged or exported. It runs with your own permissions, so only use scripts you trust.

### Choosing and using a Shortcut

Pick from the list the app reads from the Shortcuts app. If it cannot read the list, type the exact name. Shortcut names are never written to logs or exported settings. The app cannot verify that a Shortcut will run, and a Shortcut that needs approval or interaction may not complete unattended.

**Shortcut input is off by default.** If you turn it on for an action you can pass the sender title, the activity type and the time as JSON text; message text is never sent. In Shortcuts, accept text input, add **Get Dictionary from Input**, then **Get Dictionary Value** with the key `sender`, `activity` or `time`. A sender can be missing, so handle that case. This input flow has not been verified end to end on macOS 15.

## 6. Activity and Diagnostics (Advanced)

**Activity** lists recent detections: type, time, whether a selected person matched and whether a Shortcut ran; message text is not part of normal history, which is kept for 30 days by default. **Diagnostics** shows service health and holds recovery and maintenance actions, including **Copy diagnostic details** (sanitized, but still read it before sharing) and the runtime and profile actions below. Gap periods, when Snapchat could not be seen, are recorded and their start times are approximate.

## 7. Updating

- **The app.** From version 1.1.0 the app can update itself: **Check for Updates…** in the app menu, or the **Updates** card in Settings, which also has the switch for automatic checks (on by default). It always asks before downloading and installing, installing replaces only the app, and your files are kept. Version 1.0.0 has no updater: replace it by hand once (quit, replace **Snapchat Notify.app**, open it). You can always update by hand too. Approve a manually installed copy through Open Anyway if macOS asks. Update checks only work while the project's releases are reachable without signing in (a public repository); if the check fails, the app shows an error and carries on normally.
- **The monitoring runtime.** The app bundles a copy of the helper and Node. From version 1.3.3 the app updates that copy **by itself** the first time a new build runs, once monitoring is healthy and no setup or recovery is unfinished. It keeps a private backup, checks the result and rolls back if the new copy does not start; settings, sign-in and the Chrome profile are not touched, and the Overview says "Updated background helper to …". Monitoring stops briefly and both services (including the private Chrome window) restart, so activity can be missed for a moment. If an automatic attempt fails it is rolled back and not retried by itself: the Overview shows a notice and you can use **Preview runtime update…** in Diagnostics, review it and confirm **Update**. From 1.3.5 a **Finalizing update** screen with a progress bar covers the window while this runs; leave the app open until it finishes (if something fails it restores the old helper and offers **Continue**). Check the Snapchat page afterwards, because whether the sign-in always survives that restart is not verified. Installing 1.3.3 over an older version does this on its first launch. Screen-only changes need no runtime update; helper changes do. A fresh setup of a newer build needs none. Details and refusal rules: [reference](REFERENCE.md#managed-runtime-updates).
- **An older Chrome profile.** An older install may show **Review new Chrome profile…** in Diagnostics. It creates a new empty profile and you sign in again; the old `~/SnapChrome` profile is never touched. See [reference](REFERENCE.md#profile-switch-older-installs).
- If an update, move or profile switch is interrupted, use the recovery action offered and do not start another watcher meanwhile.

## 8. Uninstall

At the bottom of Settings, **Remove Snapchat Notify data** (managed installs only) stops monitoring and deletes the app's own files, services' definitions and private Chrome profile, and clears its preferences. You are signed out of Snapchat in that browser. It offers a settings-only export first and waits for confirmation. It leaves the app itself (drag it to the Trash), your Shortcuts, regular Chrome, caches and any older setup, including `~/SnapChrome`, which you must review by hand. A leftover older setup can stop a fresh setup from being offered. See [Uninstall](../README.md#uninstall) and [troubleshooting](TROUBLESHOOTING.md#an-older-setup-blocks-a-fresh-setup).

## 9. When something looks wrong

See [troubleshooting](TROUBLESHOOTING.md). A short version: confirm you are signed in by opening Snapchat Web from the app, check that Snapchat's own notifications work in that browser, and test with a cooperating contact.
