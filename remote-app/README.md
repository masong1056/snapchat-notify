# Snapchat Notify Remote for macOS

A small macOS app that listens to your own Snapchat Notify server over Tailscale and runs a Shortcut, program or shell line **on this Mac** when the server reports activity from a person you chose. It is a separate app from Snapchat Notify (its own bundle id, its own DMG and its own update feed) and it wraps the Go listener in [`remote-client/`](../remote-client/README.md).

> **Windows and Linux: coming later (not available yet).** Snapchat Notify Remote is available for macOS only for now. No date is promised.

Status: **preview, not released.** Protocol and safety rules are in [`docs/REMOTE.md`](../docs/REMOTE.md).

## What the app does

* **Setup:** Welcome → Tailscale check → Connect → Choose what to run → Finish. In Connect you type the server's address, the **fingerprint shown on the server's Remote Devices screen** (typed by you, so a look-alike server can't be accepted), the one-time pairing code, and a name for this device. Then the server's owner approves it.
* **Status, Commands, Activity, Settings:** connection state, the commands this Mac will run (with Test, enable/disable, remove), the last runs (time, command name, event kind, result; no message text, names or output), start-at-login, updates, and Forget.
* **Background listener:** optional, per user. It is a launchd agent named `com.snapchat-notify.remote-client` at `~/Library/LaunchAgents/` that runs the bundled core's `listen`. The app only rewrites or removes that file if its Label and program path are the Remote app's own; at launch it repairs the path if you moved or updated the app. Logs go to `~/Library/Logs/SnapchatNotifyRemote/`.
* **Menu-bar item** shows the connection state and opens the window.
* **Updates:** Sparkle with this app's own feed and key. Automatic checks are on, and you are always asked before anything installs. Updates are on in a packaged build, using the public key in `Info.plist`; a build without a valid key keeps them off. The app is released together with Snapchat Notify (one version, one tag) and the release workflow refuses to ship it if that key were a placeholder; see `docs/RELEASING.md`.

## Safety rules kept

* The server never sends command text; only an event kind and a person id. What runs is only what you added here.
* Commands run without a shell unless you chose "Shell line", and arguments are passed one by one, never joined into a string.
* The pairing code is a one-time code and is passed to the bundled core as a command argument for the few seconds pairing runs (it also needs the owner's approval, and it expires). No code, key or fingerprint is logged.
* The device key is kept in your login Keychain (not synced to iCloud). A key file from an earlier version in `~/Library/Application Support/SnapchatNotifyRemote/` is moved in automatically the first time the app's core runs, and your pairing keeps working. If the Keychain can't be used, the old file keeps working and nothing is regenerated.

## Build

Needs Xcode (Swift 6) and Go. From the repository root:

```sh
sh remote-app/make-remote-dmg.sh
```

This builds the universal Go core (arm64 + amd64, joined with `lipo`), the universal app, signs inside-out (Sparkle helpers, framework, core, app; ad-hoc unless `SIGN_IDENTITY` is set), checks the signature, and writes `remote-app/build/Snapchat-Notify-Remote-<version>.dmg` and its `.sha256`. The app icon is `remote-app/AppIcon.icon` (the owner's Icon Composer file, never modified), compiled with `actool` like the Snapchat Notify icon; `remote-app/AppIcon.icns` is its precompiled fallback for machines without Xcode 26 or newer. The DMG has the same yellow window with plates, an arrow and an Applications link as the Snapchat Notify one (see `docs/RELEASING.md`) and uses the app icon as its volume icon.

## Test

```sh
swift test --package-path remote-app
```

For Intel: `swift build --package-path remote-app --build-tests --arch x86_64`, then `arch -x86_64 /usr/bin/xcrun xctest remote-app/.build/out/Products/Debug/RemoteCoreTests.xctest`. One test starts and stops a **real** launchd item and is skipped unless you set `SNR_LIVE_LAUNCHD=1`.

## Not verified yet

* The windows were not looked at on screen (no screen access while building); the app was launched and stayed running, nothing more.
* Real Tailscale, a real server on another Mac, and live Snapchat events.
* Gatekeeper's behaviour for the ad-hoc-signed DMG on a Mac that downloaded it.
* Updates (no key yet), and Windows/Linux.
