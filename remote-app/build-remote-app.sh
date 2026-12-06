#!/bin/sh
# Builds "Snapchat Notify Remote.app": the SwiftUI shell plus the Go listener core, as one universal app.
#   sh remote-app/build-remote-app.sh
# "-" is ad-hoc signing and needs no account. The app has no icon file on purpose (the Snapchat Notify icon is not used here).
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
REPO=$(dirname "$ROOT")
OUTPUT="$ROOT/build"
APP="$OUTPUT/Snapchat Notify Remote.app"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT/Info.plist")
case "$VERSION" in
    ''|*[!0-9.]*) echo "Unexpected app version: $VERSION" >&2; exit 1 ;;
esac

mkdir -p "$OUTPUT"
# The Go core: standard library only, one binary per CPU type, joined into a universal file.
GOTMP=$(mktemp -d "$OUTPUT/go-XXXXXX")
trap 'rm -rf "$GOTMP"' EXIT INT TERM
for goarch in arm64 amd64; do
    (cd "$REPO/remote-client" && CGO_ENABLED=0 GOOS=darwin GOARCH=$goarch \
        go build -trimpath -ldflags "-s -w -X github.com/masong1056/snapchat-notify/remote-client/internal/app.Version=$VERSION" \
        -o "$GOTMP/core-$goarch" ./cmd/snapchat-notify-remote)
done

swift build --package-path "$ROOT" -c release --arch arm64 --arch x86_64
BIN=$(swift build --package-path "$ROOT" -c release --arch arm64 --arch x86_64 --show-bin-path)

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Frameworks" "$APP/Contents/Resources"
cp "$BIN/SnapchatNotifyRemote" "$APP/Contents/MacOS/SnapchatNotifyRemote"
cp "$ROOT/Info.plist" "$APP/Contents/Info.plist"
lipo -create "$GOTMP/core-arm64" "$GOTMP/core-amd64" -output "$APP/Contents/Helpers/snapchat-notify-remote"
chmod 755 "$APP/Contents/Helpers/snapchat-notify-remote"
ditto "$BIN/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
cp "$REPO/LICENSE" "$APP/Contents/Resources/LICENSE"

sign() {
    if [ "$SIGN_IDENTITY" = "-" ]; then
        codesign --force --sign - "$@"
    else
        codesign --force --sign "$SIGN_IDENTITY" --options runtime --timestamp "$@"
    fi
}
# Inside-out, no --deep when signing: Sparkle's helpers, the framework, the Go core, then the app.
SPARKLE_B="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
[ -d "$SPARKLE_B" ] || { echo "Unexpected Sparkle.framework layout." >&2; exit 1; }
sign --preserve-metadata=entitlements "$SPARKLE_B/XPCServices/Installer.xpc"
sign --preserve-metadata=entitlements "$SPARKLE_B/XPCServices/Downloader.xpc"
sign "$SPARKLE_B/Autoupdate"
sign --preserve-metadata=entitlements "$SPARKLE_B/Updater.app"
sign "$APP/Contents/Frameworks/Sparkle.framework"
sign "$APP/Contents/Helpers/snapchat-notify-remote"
sign "$APP"

codesign --verify --deep --strict --verbose=2 "$APP"
echo "App:  $(lipo -archs "$APP/Contents/MacOS/SnapchatNotifyRemote")"
echo "Core: $(lipo -archs "$APP/Contents/Helpers/snapchat-notify-remote")"
[ "$("$APP/Contents/Helpers/snapchat-notify-remote" version)" = "$VERSION" ] || { echo "The listener reports a different version." >&2; exit 1; }
printf 'Built: %s (version %s)\n' "$APP" "$VERSION"
