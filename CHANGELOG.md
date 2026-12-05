# Changelog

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
