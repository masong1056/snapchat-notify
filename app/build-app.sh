#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
OUTPUT="$ROOT/build"
APP="$OUTPUT/Snapchat Notify.app"
swift build --package-path "$ROOT" -c release --arch arm64 --arch x86_64
BIN=$(swift build --package-path "$ROOT" -c release --arch arm64 --arch x86_64 --show-bin-path)
mkdir -p "$APP/Contents/MacOS"
cp "$BIN/SnapchatNotify" "$APP/Contents/MacOS/SnapchatNotify"
cp "$ROOT/Info.plist" "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"
lipo -archs "$APP/Contents/MacOS/SnapchatNotify"
file "$APP/Contents/MacOS/SnapchatNotify"
rm -f "$OUTPUT/Snapchat Notify.zip"
ditto -c -k --keepParent "$APP" "$OUTPUT/Snapchat Notify.zip"
printf 'Built: %s\nArchive: %s\n' "$APP" "$OUTPUT/Snapchat Notify.zip"
