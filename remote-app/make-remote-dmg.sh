#!/bin/sh
# Builds the Remote app's disk image (a plain drag-to-Applications image) and its SHA-256 file.
#   sh remote-app/make-remote-dmg.sh
# Output (in remote-app/build): Snapchat-Notify-Remote-<version>.dmg and .dmg.sha256
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
OUTPUT="$ROOT/build"
APP="${APP:-$OUTPUT/Snapchat Notify Remote.app}"
[ -d "$APP" ] || sh "$ROOT/build-remote-app.sh"
VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")
case "$VERSION" in
    ''|*[!0-9.]*) echo "Unexpected app version: $VERSION" >&2; exit 1 ;;
esac
codesign --verify --deep --strict "$APP"
ARCHS=$(lipo -archs "$APP/Contents/MacOS/SnapchatNotifyRemote")
case "$ARCHS" in
    *arm64*x86_64*|*x86_64*arm64*) ;;
    *) echo "The app is not universal: $ARCHS" >&2; exit 1 ;;
esac
DMG="$OUTPUT/Snapchat-Notify-Remote-$VERSION.dmg"
WORK=$(mktemp -d "$OUTPUT/dmg-work-XXXXXX")
MOUNT=""
cleanup() {
    if [ -n "$MOUNT" ] && [ -d "$MOUNT" ]; then hdiutil detach -quiet -force "$MOUNT" >/dev/null 2>&1 || true; fi
    rm -rf "$WORK"
}
trap cleanup EXIT INT TERM
mkdir "$WORK/stage"
ditto "$APP" "$WORK/stage/$(basename "$APP")"
ln -s /Applications "$WORK/stage/Applications"
rm -f "$DMG" "$DMG.sha256"
hdiutil create -quiet -volname "Snapchat Notify Remote $VERSION" -srcfolder "$WORK/stage" -fs HFS+ -format UDZO "$DMG"
hdiutil verify -quiet "$DMG"
MOUNT="$WORK/mount"
mkdir "$MOUNT"
hdiutil attach -readonly -nobrowse -noverify -mountpoint "$MOUNT" "$DMG" >/dev/null
[ -d "$MOUNT/$(basename "$APP")" ] || { echo "The app is missing from the image." >&2; exit 1; }
[ "$(readlink "$MOUNT/Applications")" = "/Applications" ] || { echo "The Applications link is wrong." >&2; exit 1; }
codesign --verify --deep --strict "$MOUNT/$(basename "$APP")"
hdiutil detach -quiet "$MOUNT"
MOUNT=""
(cd "$OUTPUT" && shasum -a 256 "$(basename "$DMG")" > "$(basename "$DMG").sha256")
printf 'DMG: %s\nSHA-256: %s\n' "$DMG" "$(cut -d ' ' -f 1 "$DMG.sha256")"
