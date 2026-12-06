#!/bin/sh
# Builds the distributable disk image from the built app.
#
#   sh app/make-dmg.sh                 ad-hoc signed DMG (default; needs no account or secrets)
#   APP=/path/to/App.app sh app/make-dmg.sh
#   NOTARIZE=1 SIGN_IDENTITY=... sh app/make-dmg.sh   optional, disabled by default; see docs/RELEASING.md
#
# Output (in app/build): Snapchat-Notify-<version>.dmg and Snapchat-Notify-<version>.dmg.sha256
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
OUTPUT="$ROOT/build"
APP="${APP:-$OUTPUT/Snapchat Notify.app}"
APP_NAME=$(basename "$APP")
NOTARIZE="${NOTARIZE:-0}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"

mkdir -p "$OUTPUT"
[ -d "$APP" ] || sh "$ROOT/build-app.sh"

VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")
case "$VERSION" in
    ''|*[!0-9.]*) echo "Unexpected app version: $VERSION" >&2; exit 1 ;;
esac
VOLUME_NAME="Snapchat Notify $VERSION"
DMG="$OUTPUT/Snapchat-Notify-$VERSION.dmg"
CHECKSUM="$DMG.sha256"

codesign --verify --deep --strict "$APP"
ARCHS=$(lipo -archs "$APP/Contents/MacOS/SnapchatNotify")
case "$ARCHS" in
    *arm64*x86_64*|*x86_64*arm64*) ;;
    *) echo "The app is not universal: $ARCHS" >&2; exit 1 ;;
esac

WORK=$(mktemp -d "$OUTPUT/dmg-work-XXXXXX")
MOUNT=""
cleanup() {
    if [ -n "$MOUNT" ] && [ -d "$MOUNT" ]; then hdiutil detach -quiet -force "$MOUNT" >/dev/null 2>&1 || true; fi
    rm -rf "$WORK"
}
trap cleanup EXIT INT TERM

notarize() {
    log="$WORK/notary.log"
    if [ -n "${NOTARY_KEYCHAIN_PROFILE:-}" ]; then
        xcrun notarytool submit "$1" --keychain-profile "$NOTARY_KEYCHAIN_PROFILE" --wait >"$log" 2>&1 || true
    else
        : "${NOTARY_KEY_PATH:?}" "${NOTARY_KEY_ID:?}" "${NOTARY_ISSUER_ID:?}"
        xcrun notarytool submit "$1" --key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID" \
            --issuer "$NOTARY_ISSUER_ID" --wait >"$log" 2>&1 || true
    fi
    cat "$log"
    grep -q 'status: Accepted' "$log" || { echo "Notarization was not accepted." >&2; exit 1; }
}

if [ "$NOTARIZE" = "1" ]; then
    [ "$SIGN_IDENTITY" != "-" ] || { echo "NOTARIZE=1 needs SIGN_IDENTITY set to a Developer ID Application identity." >&2; exit 1; }
    if codesign -dv "$APP" 2>&1 | grep -q 'Signature=adhoc'; then
        echo "The app is ad-hoc signed. Build it with the same SIGN_IDENTITY first (sh app/build-app.sh)." >&2
        exit 1
    fi
    [ -n "${NOTARY_KEYCHAIN_PROFILE:-}" ] || [ -n "${NOTARY_KEY_PATH:-}" ] || {
        echo "Set NOTARY_KEYCHAIN_PROFILE, or NOTARY_KEY_PATH with NOTARY_KEY_ID and NOTARY_ISSUER_ID." >&2
        exit 1
    }
    ditto -c -k --keepParent "$APP" "$WORK/app-notarize.zip"
    notarize "$WORK/app-notarize.zip"
    xcrun stapler staple "$APP"
fi

VENV="$OUTPUT/dmg-venv"
STAMP="$VENV/.requirements-sha256"
WANT=$(shasum -a 256 "$ROOT/dmg/requirements.txt" | cut -d ' ' -f 1)
if [ ! -x "$VENV/bin/dmgbuild" ] || [ "$(cat "$STAMP" 2>/dev/null || true)" != "$WANT" ]; then
    rm -rf "$VENV"
    python3 -m venv "$VENV"
    "$VENV/bin/python" -m pip install --quiet --disable-pip-version-check --require-hashes -r "$ROOT/dmg/requirements.txt"
    printf '%s\n' "$WANT" > "$STAMP"
fi

swift "$ROOT/dmg/background.swift" "$WORK/background-1x.tiff" 1
swift "$ROOT/dmg/background.swift" "$WORK/background-2x.tiff" 2
tiffutil -cat "$WORK/background-1x.tiff" "$WORK/background-2x.tiff" -out "$WORK/background.tiff" >/dev/null 2>&1
# Finder needs the 2x image to be marked 144 dpi. (-cathidpicheck rewrote it to 72 dpi, which is wrong here.)
[ "$(tiffutil -info "$WORK/background.tiff" 2>&1 | grep -c 'Resolution: 144, 144')" = "1" ] \
    || { echo "The Retina background is not marked 144 dpi." >&2; exit 1; }
# Both images must really contain the plates, the arrow and the backdrop.
swift "$ROOT/dmg/check-background.swift" "$WORK/background.tiff"

# The volume icon is a read-only copy of the app's own icon; the icon files are never modified.
VOLUME_ICON=""
[ ! -f "$APP/Contents/Resources/AppIcon.icns" ] || VOLUME_ICON="$APP/Contents/Resources/AppIcon.icns"

rm -f "$DMG" "$CHECKSUM"
"$VENV/bin/dmgbuild" -s "$ROOT/dmg/settings.py" \
    -D "app=$APP" -D "background=$WORK/background.tiff" -D "volume_icon=$VOLUME_ICON" \
    "$VOLUME_NAME" "$DMG"
hdiutil verify -quiet "$DMG"

# Mount the finished image read-only and check what a user will actually see.
MOUNT="$WORK/mount"
mkdir "$MOUNT"
hdiutil attach -readonly -nobrowse -noverify -mountpoint "$MOUNT" "$DMG" >/dev/null
[ -d "$MOUNT/$APP_NAME" ] || { echo "The app is missing from the image." >&2; exit 1; }
[ -L "$MOUNT/Applications" ] && [ "$(readlink "$MOUNT/Applications")" = "/Applications" ] || { echo "The Applications link is wrong." >&2; exit 1; }
[ -f "$MOUNT/.DS_Store" ] && [ -f "$MOUNT/.background.tiff" ] || { echo "The window layout is missing." >&2; exit 1; }
cmp -s "$WORK/background.tiff" "$MOUNT/.background.tiff" || { echo "The background in the image differs from the one built." >&2; exit 1; }
swift "$ROOT/dmg/check-background.swift" "$MOUNT/.background.tiff"
codesign --verify --deep --strict "$MOUNT/$APP_NAME"
cmp -s "$APP/Contents/Resources/runtime/manifest.json" "$MOUNT/$APP_NAME/Contents/Resources/runtime/manifest.json" \
    || { echo "The packaged runtime manifest differs from the built app." >&2; exit 1; }
hdiutil detach -quiet "$MOUNT"
MOUNT=""

if [ "$NOTARIZE" = "1" ]; then
    codesign --force --sign "$SIGN_IDENTITY" --timestamp "$DMG"
    notarize "$DMG"
    xcrun stapler staple "$DMG"
    xcrun stapler validate "$DMG"
    spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"
fi

(cd "$OUTPUT" && shasum -a 256 "$(basename "$DMG")" > "$(basename "$CHECKSUM")")
printf 'Volume: %s\nDMG: %s\nSHA-256: %s\n' "$VOLUME_NAME" "$DMG" "$(cut -d ' ' -f 1 "$CHECKSUM")"
