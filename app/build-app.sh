#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
OUTPUT="$ROOT/build"
APP="$OUTPUT/Snapchat Notify.app"
REPO=$(dirname "$ROOT")
# Release builds are universal (arm64 + x86_64) and are the default. SNAP_BUILD_ARCH=arm64 or x86_64 makes a
# single-architecture build for LOCAL TESTING ONLY: it needs only the Command Line Tools (the universal build
# needs full Xcode), is written to build/local-test-<arch>/, and produces no zip. Never release from it.
SNAP_BUILD_ARCH="${SNAP_BUILD_ARCH:-}"
case "$SNAP_BUILD_ARCH" in
    "") ;;
    arm64) NODE_ARCH=arm64 ;;
    x86_64) NODE_ARCH=x64 ;;
    *) echo "SNAP_BUILD_ARCH must be unset, arm64 or x86_64." >&2; exit 1 ;;
esac
if [ -n "$SNAP_BUILD_ARCH" ]; then
    OUTPUT="$ROOT/build/local-test-$SNAP_BUILD_ARCH"
    APP="$OUTPUT/Snapchat Notify.app"
    mkdir -p "$OUTPUT"
    echo "LOCAL TEST BUILD ($SNAP_BUILD_ARCH only). Not universal and not for release."
fi
# "-" is ad-hoc signing and needs no account. A Developer ID identity is only for a later notarized release
# (see docs/RELEASING.md); it must be applied here because the runtime manifest hashes the signed node binary.
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
VERSION=24.22.3
CACHE="${HOME}/Library/Caches/SnapchatNotify/node-v$VERSION"
mkdir -p "$CACHE"
SUMS="$CACHE/SHASUMS256.txt"
if [ ! -f "$SUMS" ]; then
    curl --fail --silent --show-error --location --proto '=https' --tlsv1.2 \
        "https://nodejs.org/dist/v$VERSION/SHASUMS256.txt" -o "$SUMS.part"
    mv "$SUMS.part" "$SUMS"
fi
for arch in arm64 x64; do
    name="node-v$VERSION-darwin-$arch.tar.gz"
    case "$arch" in
        arm64) expected=ff6e17d4874b76d272212b908cc020d6e815fba5a6c7eaaa06add725840307fd ;;
        x64) expected=977614af0504c81045e7fd85596dbca0e5f951b96681516dadafedcca8c447f7 ;;
    esac
    grep -Fqx "$expected  $name" "$SUMS" || { echo "Official Node checksum list does not match the pinned hash." >&2; exit 1; }
    if [ ! -f "$CACHE/$name" ]; then
        curl --fail --silent --show-error --location --proto '=https' --tlsv1.2 \
            "https://nodejs.org/dist/v$VERSION/$name" -o "$CACHE/$name.part"
        mv "$CACHE/$name.part" "$CACHE/$name"
    fi
    actual=$(shasum -a 256 "$CACHE/$name" | cut -d ' ' -f 1)
    [ "$actual" = "$expected" ] || { echo "Node archive checksum mismatch: $arch" >&2; exit 1; }
    tar -xOf "$CACHE/$name" "node-v$VERSION-darwin-$arch/bin/node" > "$CACHE/node-$arch"
    chmod 700 "$CACHE/node-$arch"
done
if [ -z "$SNAP_BUILD_ARCH" ]; then
    swift build --package-path "$ROOT" -c release --arch arm64 --arch x86_64
    BIN=$(swift build --package-path "$ROOT" -c release --arch arm64 --arch x86_64 --show-bin-path)
else
    # A target triple (not --arch) keeps SwiftPM on its own build system, which works without full Xcode.
    swift build --package-path "$ROOT" -c release --triple "$SNAP_BUILD_ARCH-apple-macosx15.0"
    BIN=$(swift build --package-path "$ROOT" -c release --triple "$SNAP_BUILD_ARCH-apple-macosx15.0" --show-bin-path)
fi
RES="$APP/Contents/Resources/runtime"
mkdir -p "$APP/Contents/MacOS" "$RES/helper"
for old in "$RES"/helper/*.js; do [ ! -f "$old" ] || rm -f "$old"; done
cp "$BIN/SnapchatNotify" "$APP/Contents/MacOS/SnapchatNotify"
# Sparkle (updates). SwiftPM leaves a universal Sparkle.framework next to the executable; the executable finds it
# through the @executable_path/../Frameworks rpath set in Package.swift.
rm -rf "$APP/Contents/Frameworks"
mkdir -p "$APP/Contents/Frameworks"
ditto "$BIN/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
cp "$ROOT/Info.plist" "$APP/Contents/Info.plist"
rm -rf "$APP/Contents/Resources/AppIcon.icon"
ditto "$ROOT/AppIcon.icon" "$APP/Contents/Resources/AppIcon.icon"
XCODE_MAJOR=$(xcodebuild -version 2>/dev/null | sed -n 's/^Xcode \([0-9][0-9]*\).*/\1/p')
if [ "${XCODE_MAJOR:-0}" -ge 26 ]; then
    ICON_OUTPUT=$(mktemp -d "$OUTPUT/icon-XXXXXX")
    xcrun actool "$ROOT/AppIcon.icon" --compile "$ICON_OUTPUT" \
        --platform macosx --minimum-deployment-target 15.0 --app-icon AppIcon \
        --output-partial-info-plist "$ICON_OUTPUT/icon-info.plist"
    test -f "$ICON_OUTPUT/AppIcon.icns"
    test -f "$ICON_OUTPUT/Assets.car"
    cp "$ICON_OUTPUT/AppIcon.icns" "$ICON_OUTPUT/Assets.car" "$APP/Contents/Resources/"
    rm -f "$ICON_OUTPUT/AppIcon.icns" "$ICON_OUTPUT/Assets.car" "$ICON_OUTPUT/icon-info.plist"
    rmdir "$ICON_OUTPUT"
else
    echo "Xcode 26 or newer is unavailable; using the precompiled app icon."
    cp "$ROOT/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
    rm -f "$APP/Contents/Resources/Assets.car"
    /usr/libexec/PlistBuddy -c 'Delete :CFBundleIconName' "$APP/Contents/Info.plist"
fi
for source in "$REPO"/helper/*.js; do cp "$source" "$RES/helper/"; done
cp "$ROOT/runtime-node.json" "$RES/node-version.json"
tar -xOf "$CACHE/node-v$VERSION-darwin-arm64.tar.gz" "node-v$VERSION-darwin-arm64/LICENSE" > "$RES/NODE-LICENSE"
if [ -z "$SNAP_BUILD_ARCH" ]; then
    lipo -create "$CACHE/node-arm64" "$CACHE/node-x64" -output "$RES/node"
else
    cp "$CACHE/node-$NODE_ARCH" "$RES/node"
fi
chmod 755 "$RES/node"
if [ "$SIGN_IDENTITY" = "-" ]; then
    codesign --force --sign - "$RES/node"
else
    codesign --force --sign "$SIGN_IDENTITY" --options runtime --timestamp \
        --entitlements "$ROOT/node.entitlements" "$RES/node"
fi
# Sign Sparkle's nested code inside-out, then the framework, then (below) the app. No --deep when signing.
SPARKLE_B="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
[ -d "$SPARKLE_B" ] || { echo "Unexpected Sparkle.framework layout." >&2; exit 1; }
sign_sparkle() {
    if [ "$SIGN_IDENTITY" = "-" ]; then
        codesign --force --sign - "$@"
    else
        codesign --force --sign "$SIGN_IDENTITY" --options runtime --timestamp "$@"
    fi
}
sign_sparkle --preserve-metadata=entitlements "$SPARKLE_B/XPCServices/Installer.xpc"
sign_sparkle --preserve-metadata=entitlements "$SPARKLE_B/XPCServices/Downloader.xpc"
sign_sparkle "$SPARKLE_B/Autoupdate"
sign_sparkle --preserve-metadata=entitlements "$SPARKLE_B/Updater.app"
sign_sparkle "$APP/Contents/Frameworks/Sparkle.framework"
"$RES/node" -e '
const fs = require("node:fs"), path = require("node:path"), crypto = require("node:crypto");
const dir = process.argv[1];
const record = JSON.parse(fs.readFileSync(path.join(dir, "node-version.json"), "utf8"));
const sha = file => crypto.createHash("sha256").update(fs.readFileSync(file)).digest("hex");
if (record.nodeVersion !== process.versions.node ||
    record.arm64ArchiveSha256 !== sha(process.argv[2]) || record.x64ArchiveSha256 !== sha(process.argv[3])) {
  throw new Error("Runtime version record does not match the verified Node archives.");
}
const files = ["node", "NODE-LICENSE", "node-version.json", ...fs.readdirSync(path.join(dir, "helper")).sort().map(f => `helper/${f}`)];
const hashes = Object.fromEntries(files.map(f => [f, sha(path.join(dir, f))]));
const bundle = crypto.createHash("sha256").update(JSON.stringify(hashes)).digest("hex");
fs.writeFileSync(path.join(dir, "manifest.json"), JSON.stringify({ version: 1, nodeVersion: process.version, bundle, historySchema: 2, contactsSchema: 1, files: hashes }, null, 2) + "\n");
' "$RES" "$CACHE/node-v$VERSION-darwin-arm64.tar.gz" "$CACHE/node-v$VERSION-darwin-x64.tar.gz"
if [ "$SIGN_IDENTITY" = "-" ]; then
    codesign --force --sign - "$APP"
else
    codesign --force --sign "$SIGN_IDENTITY" --options runtime --timestamp "$APP"
fi
codesign --verify --deep --strict --verbose=2 "$APP"
lipo -archs "$APP/Contents/MacOS/SnapchatNotify"
file "$APP/Contents/MacOS/SnapchatNotify"
lipo -archs "$RES/node"
codesign --verify --strict "$RES/node"
if [ -n "$SNAP_BUILD_ARCH" ]; then
    printf 'Built (LOCAL TEST, %s only, not for release): %s\n' "$SNAP_BUILD_ARCH" "$APP"
    exit 0
fi
rm -f "$OUTPUT/Snapchat Notify.zip"
ditto -c -k --keepParent "$APP" "$OUTPUT/Snapchat Notify.zip"
printf 'Built: %s\nArchive: %s\n' "$APP" "$OUTPUT/Snapchat Notify.zip"
