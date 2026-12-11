# Releasing

How a release of Snapchat Notify is built, packaged and published. The default path is **ad-hoc signed** and needs no Apple Developer account and no secrets. Notarization is prepared but **off** and has **not been tested**, because no Developer ID certificate has been available.

## Build the DMG locally

Requirements: macOS 15+, Xcode 26 or later, `python3`, and network access (the build downloads the pinned Node release and installs a hash-pinned DMG tool).

```sh
sh app/build-app.sh
sh app/make-dmg.sh
```

**Local test build without full Xcode (not for release).** The universal build above needs full Xcode. On a Mac with only the Command Line Tools, set `SNAP_BUILD_ARCH` to `arm64` or `x86_64` (your Mac's architecture) to build one architecture instead:

```sh
SNAP_BUILD_ARCH=x86_64 sh app/build-app.sh
```

The app is written to `app/build/local-test-<arch>/Snapchat Notify.app`, is ad-hoc signed and verified the same way, uses only that architecture's pinned, checksum-verified Node, and makes no zip. It is for testing on that Mac only; `release.yml` and the DMG scripts always use the default universal build.

`make-dmg.sh` builds the app first if `app/build/Snapchat Notify.app` is missing. It writes, in `app/build`:

- `Snapchat-Notify-<version>.dmg`, volume name `Snapchat Notify <version>`.
- `Snapchat-Notify-<version>.dmg.sha256`, which `shasum -a 256 -c` can check.

The version comes from `CFBundleShortVersionString` in `app/Info.plist`. The script refuses an app that is not universal or fails `codesign --verify`, then mounts the finished image read-only and checks that the app, the Applications link, the window layout and the runtime manifest are present and that the app inside still verifies.

What is reproducible: the contents, the window layout and the checks. The DMG file itself is **not** bit-for-bit reproducible, because the disk image format embeds timestamps and identifiers, so compare the app, not the DMG hash, between machines.

How the window is made:

- `app/dmg/background.swift` draws the background (the app's yellow look: light yellow gradient, white plates behind the icons and a yellow arrow) at 1x and 2x, and `tiffutil` combines them into one TIFF whose Retina image is marked 144 dpi (the script fails if it is not). The icon centres in `background.swift` must match `icon_locations` in `app/dmg/settings.py`. `app/dmg/check-background.swift` runs on the built and the mounted background and fails the build if the plates, arrow pill or backdrop are not in both images.
- `app/dmg/settings.py` sets the window size, icon size and icon positions.
- `app/dmg/requirements.txt` pins `dmgbuild`, `ds_store` and `mac_alias` by hash, and the script installs them with `--require-hashes` into `app/build/dmg-venv`. `dmgbuild` writes the Finder view settings directly, so no Finder or GUI session is needed. Keep `dmgbuild` at 1.6.7 or newer: earlier versions also wrote a background bookmark that newer Finder versions can ignore, which leaves the window plain with no background (reported upstream as dmgbuild issue 273).
- The volume icon is a read-only copy of the app's own `AppIcon.icns`; no icon file is modified.
- `remote-app/make-remote-dmg.sh` reuses these same files (`background.swift` with its own title and subtitle, `check-background.swift`, `settings.py`, the hash-pinned `requirements.txt`, installed into `remote-app/build/dmg-venv`) and runs the same checks (144 dpi, plates, arrow, Applications link, layout, volume icon, signature). Changing the icon positions or the plates therefore affects both images.

## Release checklist

1. Set the new version in `app/Info.plist` **and the same version and build in `remote-app/Info.plist`** (Snapchat Notify Remote is released together with the app: one version, one tag; the workflow stops if they differ). The version is `CFBundleShortVersionString`, and `CFBundleVersion` as a whole number higher than the previous release; Sparkle compares the latter). In `CHANGELOG.md`, rename the finished entries from "Unreleased" to a `## <version>` heading: that section is shown as the release notes in the update window, and the release workflow fails early if it is missing or empty (`sh app/changelog-section.sh <version>` prints it so you can check).
2. Run the tests on Apple Silicon and under Rosetta (see the README, Build and development). The release workflow does not run the tests.
3. Merge to `main`, then tag and push: `git tag v<version>` and `git push origin v<version>`. The tag must equal `v` plus the Info.plist version, or the workflow stops.
4. The **Release** workflow (`.github/workflows/release.yml`) builds the universal app, makes the DMG, checks the SHA-256 file and creates a GitHub Release with the DMG and the `.sha256` file attached, plus the update zip and `appcast.xml` when the `SPARKLE_ED_PRIVATE_KEY` secret exists (see Updates below). It also builds Snapchat Notify Remote and attaches its DMG, `.sha256`, and (with its own secret) its zip and `appcast-remote.xml` (see Snapchat Notify Remote below). The release is created only after every build step succeeded. The release is a **draft** until you publish it, unless the repository variable `RELEASE_PUBLISH` is `true`.
5. Download the DMG from the draft, open it, install, and check the first launch before publishing.
6. Helper (`helper/*.js`) changes reach installed copies by themselves: from 1.3.3 the new app applies its bundled runtime on its first launch (backup, health check, rollback; one attempt per bundled runtime, see REFERENCE.md ▸ Managed runtime updates). From 1.3.5 the app shows a blocking Finalizing update screen with a staged progress bar while it does this. Nothing extra is needed at release time, but mention helper changes in the CHANGELOG so a user who sees the "Updated background helper" notice knows why. Older installed apps (before 1.3.3) still need the manual **Preview runtime update…** once.

Running the workflow by hand (Actions ▸ Release ▸ Run workflow) only builds and uploads the files as a workflow artifact; it creates no release. It must be on the default branch to appear in that list.

GitHub-hosted macOS runners are billed at a higher rate than Linux ones for private repositories; public repositories are free.

## Updates (Sparkle)

The app checks `https://github.com/masong1056/snapchat-notify/releases/latest/download/appcast.xml` (`SUFeedURL` in `app/Info.plist`). GitHub resolves `latest` to the newest release that is **not** a draft or pre-release, so an update is only offered after you publish a release. Each release carries the DMG (for new installs) and a zip plus `appcast.xml` (for the updater).

**Keys.** Sparkle verifies every update with an EdDSA (ed25519) key pair. The public half is `SUPublicEDKey` in `app/Info.plist`. The private half is in the maintainer's login keychain under the account `snapchat-notify-release` and, for CI, in the repository secret `SPARKLE_ED_PRIVATE_KEY`. It must never be committed, printed or pasted anywhere. If it is lost, installed copies can never be updated again (they only accept the old public key) and people must reinstall by hand. If it leaks, replace the key pair and ship a new public key by hand.

To store the key as a secret, build once (so `swift build` fetches Sparkle's tools), export the key to a private temporary file, upload it, then delete the file:

```sh
app/.build/artifacts/sparkle/Sparkle/bin/generate_keys --account snapchat-notify-release -x "$HOME/sparkle-private.key"
```

```sh
gh secret set SPARKLE_ED_PRIVATE_KEY < "$HOME/sparkle-private.key"
```

```sh
rm -P "$HOME/sparkle-private.key"
```

**Per release.** `CFBundleVersion` is what Sparkle compares, so it must be a whole number that is higher than the previous release; increase it together with `CFBundleShortVersionString`. `app/make-appcast.sh` refuses anything else. The workflow then runs `sh app/make-appcast.sh`, which zips the signed app (`ditto`, keeping the parent folder), signs the zip with the key from `SPARKLE_ED_PRIVATE_KEY` (passed to `sign_update` on stdin, never on a command line) and writes a one-item `appcast.xml` pointing at the release's zip. **Release notes:** the item also carries the `CHANGELOG.md` section for the app version (`## <version>`) as a Markdown `<description>`, which Sparkle shows in the update window; `app/changelog-section.sh` extracts it, and both it and `make-appcast.sh` stop with an error if the section is missing or empty. The workflow checks this first, even when no signing key is set. The first release with an updater must be a new version (1.1.0, build 2 or higher): 1.0.0 has no updater and its users install 1.1.0 by hand once.

**Never delete `appcast.xml` or the update zip from a published release.** The app's update check reads `appcast.xml` from the latest published release; if it is missing, every installed copy shows "An error occurred in retrieving update information". If it happens, re-upload the original files from the release run's workflow artifact (Actions ▸ Release ▸ the run ▸ Artifacts; kept for a limited time) with `gh release upload v<version> <zip> appcast.xml`, which keeps the signature valid. Do not regenerate them by hand. The DMG and `.sha256` are separate and may be replaced independently.

**Without the secret** the workflow still builds and attaches the DMG; the appcast step logs a notice, no zip or `appcast.xml` is attached, and installed copies are not offered that release. Publishing a release without `appcast.xml` makes update checks fail with an error for everyone until the next release has one, because `latest` points at it.

**Nested code signing.** `app/build-app.sh` copies `Sparkle.framework` into `Contents/Frameworks` and signs, inside-out and without `--deep`: the two XPC services, the `Autoupdate` helper, `Updater.app`, the framework, and finally the app. With a Developer ID identity these use the hardened runtime and a secure timestamp. The final `codesign --verify --deep --strict` is a check only.

**Private repository.** While the repository is private, release assets need a signed-in GitHub account, so other people's copies cannot fetch the appcast or the zip and their update check fails. Updates work for others only once the repository (or at least its releases) is public.

**Tested:** one update from a 1.0.0 test build to a 1.0.1 (build 2) test build on Apple Silicon, using a local web server, a throwaway key and the real Sparkle download, verify and install-on-quit steps; the updated app passed `codesign --verify --deep --strict`. **Unverified:** a real download from GitHub, clicking through Sparkle's update window, Gatekeeper behaviour for the updated copy, Intel hardware, and the workflow run with the real secret (it has only been checked as YAML and by running `make-appcast.sh` locally).

## Snapchat Notify Remote (released together)

The Remote app for macOS (`remote-app/`) ships from the same tag and the same workflow run, with its own files and its own update key.

| File | What it is |
|---|---|
| `Snapchat-Notify-Remote-<version>.dmg` and `.dmg.sha256` | The Remote app's disk image (same window design as the Snapchat Notify one, with its own title and the Remote icon). |
| `Snapchat-Notify-Remote-<version>.zip` | Signed update archive. Needs the secret below. |
| `appcast-remote.xml` | The Remote app's update feed. Its `SUFeedURL` is `https://github.com/masong1056/snapchat-notify/releases/latest/download/appcast-remote.xml`. |

**One version.** `remote-app/Info.plist` must have exactly the same `CFBundleShortVersionString` and `CFBundleVersion` as `app/Info.plist`, and the tag must be `v<that version>`. The workflow fails before building anything if they differ. The Go core's `version` reports the same number (it is injected at build time). The CHANGELOG section for the version is used as the Remote update notes too.

**Its own key.** The Remote app uses a separate Sparkle key pair so the two apps can never sign for each other. The public half is `SUPublicEDKey` in `remote-app/Info.plist` (the real public key is set; it began as a placeholder). The private half goes into the repository secret `SPARKLE_ED_PRIVATE_KEY_REMOTE` and is never committed, pasted or logged. `remote-app/make-remote-appcast.sh` hands it to `sign_update` on stdin, like the server script. Generate it once on a Mac (build once first, so SwiftPM fetches Sparkle's tools):

```sh
swift build --package-path remote-app
```

```sh
remote-app/.build/artifacts/sparkle/Sparkle/bin/generate_keys --account snapchat-notify-remote-release
```

The second command prints the **public** key. Put it in `remote-app/Info.plist` as `SUPublicEDKey`. Then export the private key to a temporary file, store it as the secret and delete the file:

```sh
remote-app/.build/artifacts/sparkle/Sparkle/bin/generate_keys --account snapchat-notify-remote-release -x "$HOME/sparkle-remote-private.key"
```

```sh
gh secret set SPARKLE_ED_PRIVATE_KEY_REMOTE < "$HOME/sparkle-remote-private.key"
```

```sh
rm -P "$HOME/sparkle-remote-private.key"
```

**What the workflow does in each case**

* **Placeholder public key (not the case now; the real public key is in `remote-app/Info.plist`):** the Remote app is **not built or attached**; the run logs a warning and produces the Snapchat Notify release exactly as before. If the secret is set while the placeholder is still in `Info.plist`, the run fails (a mismatch that would ship an app that cannot verify its updates).
* **Real public key, no secret:** the Remote DMG is built and attached; the Remote zip and `appcast-remote.xml` are skipped with a notice. Installed Remote apps would not be offered the update.
* **Real public key and secret:** everything is attached.

**Never delete `appcast-remote.xml` or the Remote zip from a published release**, for the same reason as the Snapchat Notify appcast above: the Remote app's update check reads `appcast-remote.xml` from the latest release, so removing it makes every installed Remote app report an update error until the files are restored.

**Not notarized.** The Remote DMG is ad-hoc signed like the app by default. Unlike the server DMG, the workflow does not notarize it, even when `NOTARIZE` is on; the release notes say so.

**Build locally:** `sh remote-app/make-remote-dmg.sh` (needs Go; see `remote-app/README.md`).

## Notarization (disabled)

Apple only notarizes software signed with a **Developer ID Application** certificate from a paid Apple Developer account. Until then the app is ad-hoc signed, and users must approve the first launch with **Open Anyway** in System Settings ▸ Privacy & Security.

The pieces are already in place but unused:

- `SIGN_IDENTITY` for `app/build-app.sh` (default `-`, ad-hoc). With a real identity the script signs the bundled Node runtime (with `app/node.entitlements`, which allows JIT) and the app using the hardened runtime and a secure timestamp. This happens **before** the runtime manifest is written, because the manifest hashes the signed `node` binary; re-signing afterwards would break the runtime integrity checks.
- `NOTARIZE=1` for `app/make-dmg.sh`. It refuses to run with an ad-hoc app or without credentials. It notarizes and staples the app, builds the DMG, signs the DMG, notarizes and staples it, validates the ticket and runs `spctl`. The SHA-256 is computed after stapling.

Local use, once you have an account and certificate:

```sh
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" sh app/build-app.sh
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" NOTARY_KEYCHAIN_PROFILE=notary NOTARIZE=1 sh app/make-dmg.sh
```

`NOTARY_KEYCHAIN_PROFILE` is a profile stored with `xcrun notarytool store-credentials`. Instead you can set `NOTARY_KEY_PATH`, `NOTARY_KEY_ID` and `NOTARY_ISSUER_ID` for an App Store Connect API key.

In GitHub, set the repository variable `NOTARIZE` to `true` and add these repository **secrets** (none are needed for the default path):

| Secret | Contents |
| --- | --- |
| `MACOS_CERTIFICATE` | Base64 of the Developer ID Application `.p12` export. |
| `MACOS_CERTIFICATE_PASSWORD` | Password of that `.p12`. |
| `MACOS_SIGN_IDENTITY` | The identity name, as shown by `security find-identity -v -p codesigning`. |
| `NOTARY_API_KEY` | Base64 of the App Store Connect API key `.p8`. |
| `NOTARY_KEY_ID` | That key's ID. |
| `NOTARY_ISSUER_ID` | The issuer ID. |

The workflow imports the certificate into a temporary keychain and removes it and the key file at the end of the run.

**Unverified:** the whole notarization path, including whether the Developer ID signature, hardened runtime and `node.entitlements` are enough for the bundled Node runtime to start and for Apple to accept the submission. Expect to adjust the entitlements after the first real attempt. Also unverified: the release workflow itself, since it only runs on a pushed tag or a manual run from the default branch.
