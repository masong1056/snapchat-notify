#!/bin/sh
# Builds the Remote app's disk image and its SHA-256 file. The window looks like the Snapchat Notify image (same
# plates, arrow and Applications link), built with the same hash-pinned dmgbuild and the same shared files in app/dmg.
#   sh remote-app/make-remote-dmg.sh
# Output (in remote-app/build): Snapchat-Notify-Remote-<version>.dmg and .dmg.sha256
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
DMG_FILES="$(dirname "$ROOT")/app/dmg"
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
VENV="$OUTPUT/dmg-venv"
STAMP="$VENV/.requirements-sha256"
WANT=$(shasum -a 256 "$DMG_FILES/requirements.txt" | cut -d ' ' -f 1)
if [ ! -x "$VENV/bin/dmgbuild" ] || [ "$(cat "$STAMP" 2>/dev/null || true)" != "$WANT" ]; then
    rm -rf "$VENV"
    python3 -m venv "$VENV"
    "$VENV/bin/python" -m pip install --quiet --disable-pip-version-check --require-hashes -r "$DMG_FILES/requirements.txt"
    printf '%s\n' "$WANT" > "$STAMP"
fi

TITLE="Install Snapchat Notify Remote"
SUBTITLE="Drag the app onto Applications, then open it to pair with your Snapchat Notify Mac."
swift "$DMG_FILES/background.swift" "$WORK/background-1x.tiff" 1 "$TITLE" "$SUBTITLE"
swift "$DMG_FILES/background.swift" "$WORK/background-2x.tiff" 2 "$TITLE" "$SUBTITLE"
tiffutil -cat "$WORK/background-1x.tiff" "$WORK/background-2x.tiff" -out "$WORK/background.tiff" >/dev/null 2>&1
# Finder needs the 2x image to be marked 144 dpi.
[ "$(tiffutil -info "$WORK/background.tiff" 2>&1 | grep -c 'Resolution: 144, 144')" = "1" ] \
    || { echo "The Retina background is not marked 144 dpi." >&2; exit 1; }
# Both images must really contain the plates, the arrow and the backdrop.
swift "$DMG_FILES/check-background.swift" "$WORK/background.tiff"

# The volume icon is a read-only copy of the app's own icon; the icon files are never modified.
VOLUME_ICON=""
[ ! -f "$APP/Contents/Resources/AppIcon.icns" ] || VOLUME_ICON="$APP/Contents/Resources/AppIcon.icns"
APP_NAME=$(basename "$APP")

rm -f "$DMG" "$DMG.sha256"
"$VENV/bin/dmgbuild" -s "$DMG_FILES/settings.py" \
    -D "app=$APP" -D "background=$WORK/background.tiff" -D "volume_icon=$VOLUME_ICON" \
    "Snapchat Notify Remote $VERSION" "$DMG"
hdiutil verify -quiet "$DMG"

# Mount the finished image read-only and check what a user will actually see.
MOUNT="$WORK/mount"
mkdir "$MOUNT"
hdiutil attach -readonly -nobrowse -noverify -mountpoint "$MOUNT" "$DMG" >/dev/null
[ -d "$MOUNT/$APP_NAME" ] || { echo "The app is missing from the image." >&2; exit 1; }
[ -L "$MOUNT/Applications" ] && [ "$(readlink "$MOUNT/Applications")" = "/Applications" ] || { echo "The Applications link is wrong." >&2; exit 1; }
[ -f "$MOUNT/.DS_Store" ] && [ -f "$MOUNT/.background.tiff" ] || { echo "The window layout is missing." >&2; exit 1; }
cmp -s "$WORK/background.tiff" "$MOUNT/.background.tiff" || { echo "The background in the image differs from the one built." >&2; exit 1; }
swift "$DMG_FILES/check-background.swift" "$MOUNT/.background.tiff"
[ -f "$MOUNT/.VolumeIcon.icns" ] || { echo "The volume icon is missing." >&2; exit 1; }
codesign --verify --deep --strict "$MOUNT/$APP_NAME"
[ -x "$MOUNT/$APP_NAME/Contents/Helpers/snapchat-notify-remote" ] || { echo "The listener core is missing from the image." >&2; exit 1; }
hdiutil detach -quiet "$MOUNT"
MOUNT=""
(cd "$OUTPUT" && shasum -a 256 "$(basename "$DMG")" > "$(basename "$DMG").sha256")
printf 'DMG: %s\nSHA-256: %s\n' "$DMG" "$(cut -d ' ' -f 1 "$DMG.sha256")"
