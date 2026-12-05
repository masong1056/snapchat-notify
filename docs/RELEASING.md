# Releasing

How a release of Snapchat Notify is built, packaged and published. The default path is **ad-hoc signed** and needs no Apple Developer account and no secrets. Notarization is prepared but **off** and has **not been tested**, because no Developer ID certificate has been available.

## Build the DMG locally

Requirements: macOS 15+, Xcode 26 or later, `python3`, and network access (the build downloads the pinned Node release and installs a hash-pinned DMG tool).

```sh
sh app/build-app.sh
sh app/make-dmg.sh
```

`make-dmg.sh` builds the app first if `app/build/Snapchat Notify.app` is missing. It writes, in `app/build`:

- `Snapchat-Notify-<version>.dmg`, volume name `Snapchat Notify <version>`.
- `Snapchat-Notify-<version>.dmg.sha256`, which `shasum -a 256 -c` can check.

The version comes from `CFBundleShortVersionString` in `app/Info.plist`. The script refuses an app that is not universal or fails `codesign --verify`, then mounts the finished image read-only and checks that the app, the Applications link, the window layout and the runtime manifest are present and that the app inside still verifies.

What is reproducible: the contents, the window layout and the checks. The DMG file itself is **not** bit-for-bit reproducible, because the disk image format embeds timestamps and identifiers, so compare the app, not the DMG hash, between machines.

How the window is made:

- `app/dmg/background.swift` draws the background (the app's yellow look: light yellow gradient, white plates behind the icons and a yellow arrow) at 1x and 2x, and `tiffutil` combines them into one TIFF whose Retina image is marked 144 dpi (the script fails if it is not). The icon centres in `background.swift` must match `icon_locations` in `app/dmg/settings.py`.
- `app/dmg/settings.py` sets the window size, icon size and icon positions.
- `app/dmg/requirements.txt` pins `dmgbuild`, `ds_store` and `mac_alias` by hash, and the script installs them with `--require-hashes` into `app/build/dmg-venv`. `dmgbuild` writes the Finder view settings directly, so no Finder or GUI session is needed. Keep `dmgbuild` at 1.6.7 or newer: earlier versions also wrote a background bookmark that newer Finder versions can ignore, which leaves the window plain with no background (reported upstream as dmgbuild issue 273).
- The volume icon is a read-only copy of the app's own `AppIcon.icns`; no icon file is modified.

## Release checklist

1. Set the new version in `app/Info.plist` (`CFBundleShortVersionString` and `CFBundleVersion`) and add a `CHANGELOG.md` entry.
2. Run the tests on Apple Silicon and under Rosetta (see the README, Build and development). The release workflow does not run the tests.
3. Merge to `main`, then tag and push: `git tag v<version>` and `git push origin v<version>`. The tag must equal `v` plus the Info.plist version, or the workflow stops.
4. The **Release** workflow (`.github/workflows/release.yml`) builds the universal app, makes the DMG, checks the SHA-256 file and creates a GitHub Release with the DMG and the `.sha256` file attached. The release is a **draft** until you publish it, unless the repository variable `RELEASE_PUBLISH` is `true`.
5. Download the DMG from the draft, open it, install, and check the first launch before publishing.

Running the workflow by hand (Actions ▸ Release ▸ Run workflow) only builds and uploads the files as a workflow artifact; it creates no release. It must be on the default branch to appear in that list.

GitHub-hosted macOS runners are billed at a higher rate than Linux ones for private repositories; public repositories are free.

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
