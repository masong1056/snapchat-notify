# Changelog

## Unreleased

- **Remote gateway (preview, server side only, off by default):** New helper files (`helper/remote-*.js`) add an optional gateway that, once you turn it on, tells your own paired devices on your Tailscale network when a confirmed person has chat, snap, call or missed-call activity. It listens only on the Tailscale address (never Funnel), uses HTTPS with a pinned self-signed certificate, per-device Ed25519 keys, a one-time pairing code plus your approval, and Forget Device. It never sends the Snapchat name, the person's id, message text or any command. Detection, history and Shortcuts are unchanged and a Remote failure cannot affect them. There is no client app or Remote screen yet. **Needs a runtime update** to reach an existing install; the Swift app is unchanged. See [`docs/REMOTE.md`](docs/REMOTE.md).

- **Remote client core (preview, Go, not released):** New `remote-client/` folder: a cross-platform, standard-library-only Go engine that pairs with the Remote gateway (pinned certificate, device key, pairing code plus owner approval), listens over a signed event stream with reconnect and backoff, and runs only commands you configured locally (timeouts, cooldown, limits, no server-sent command text). Includes a small CLI and a live test against the real Node gateway on loopback. Also adds `remote-client/spikes/` proving Apple's TLS stack accepts the gateway's hand-built certificate when pinned. No Swift app, helper or release change; no runtime update needed. See [`remote-client/README.md`](remote-client/README.md).

- **Snapchat Notify Remote for macOS (preview, not released, separate app):** New `remote-app/` folder: a SwiftUI app (own bundle id, own update feed, own DMG) that wraps the Go listener core. A guided setup (Tailscale check, server address, typed fingerprint, one-time code, owner approval, choose what to run), then Status, Commands (Shortcut, program or shell line; Test, enable, remove), Activity and Settings pages, a menu-bar item, and an opt-in per-user background listener (a LaunchAgent that is only ever rewritten or removed if this app wrote it). The Go core now writes a private `state.json` and `status --json` lists person labels. Sparkle is wired with the Remote app's own feed (`appcast-remote.xml`) and stays switched off until a real Remote public key replaces the placeholder in `remote-app/Info.plist`. No icon is used. The Snapchat Notify app, helper, release workflow and Sparkle keys are unchanged. See [`remote-app/README.md`](remote-app/README.md).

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
