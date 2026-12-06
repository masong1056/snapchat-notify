#!/bin/sh
# Creates the signed update archive and the Sparkle appcast for the built app.
#
#   SPARKLE_ED_PRIVATE_KEY="<private key>" sh app/make-appcast.sh
#
# Output (in app/build): Snapchat-Notify-<version>.zip and appcast.xml
#
# The private key is read from the SPARKLE_ED_PRIVATE_KEY environment variable and handed to Sparkle's
# sign_update on stdin, so it never appears in a command line or a log. Without the variable the script does
# nothing and exits 0, so the DMG-only release path keeps working.
#
# Optional environment:
#   APP         path to the built app (default app/build/Snapchat Notify.app)
#   FEED_BASE   base URL the archive will be served from
#               (default https://github.com/<repo>/releases/download/v<version>; set REPO or edit below)
#   SPARKLE_KEYCHAIN_ACCOUNT   sign with a key in the login keychain instead (local testing only)
#   CHANGELOG   path to the changelog whose "## <version>" section becomes the release notes
#               (default CHANGELOG.md at the repository root)
#
# The release notes shown in Sparkle's update window are the CHANGELOG section for the app version. The script
# stops with an error if that section is missing or empty.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
OUTPUT="$ROOT/build"
APP="${APP:-$OUTPUT/Snapchat Notify.app}"
REPO="${REPO:-masong1056/snapchat-notify}"
SIGN_UPDATE="${SIGN_UPDATE:-$ROOT/.build/artifacts/sparkle/Sparkle/bin/sign_update}"

if [ -z "${SPARKLE_ED_PRIVATE_KEY:-}" ] && [ -z "${SPARKLE_KEYCHAIN_ACCOUNT:-}" ]; then
    echo "SPARKLE_ED_PRIVATE_KEY is not set: skipping the update archive and appcast. The DMG is unaffected."
    exit 0
fi

[ -d "$APP" ] || { echo "No app at $APP. Run build-app.sh first." >&2; exit 1; }
[ -x "$SIGN_UPDATE" ] || { echo "sign_update not found at $SIGN_UPDATE. Build the app first so SwiftPM fetches Sparkle." >&2; exit 1; }

PLIST="$APP/Contents/Info.plist"
VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")
BUILD=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PLIST")
MIN_OS=$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$PLIST")
case "$VERSION" in ''|*[!0-9.]*) echo "Unexpected app version: $VERSION" >&2; exit 1 ;; esac
# Sparkle compares CFBundleVersion, so it must be a whole number that goes up with every release.
case "$BUILD" in ''|*[!0-9]*) echo "CFBundleVersion must be a whole number, found: $BUILD" >&2; exit 1 ;; esac

# Release notes: the CHANGELOG section for this version, embedded as Markdown. A "]]>" in the text would end
# the CDATA block early, so it is split across two blocks.
NOTES=$(sh "$ROOT/changelog-section.sh" "$VERSION" "${CHANGELOG:-$ROOT/../CHANGELOG.md}") || exit 1
NOTES=$(printf '%s\n' "$NOTES" | sed 's/]]>/]]]]><![CDATA[>/g')

BASE="${FEED_BASE:-https://github.com/$REPO/releases/download/v$VERSION}"
ZIP_NAME="Snapchat-Notify-$VERSION.zip"
ZIP="$OUTPUT/$ZIP_NAME"
APPCAST="$OUTPUT/appcast.xml"

rm -f "$ZIP" "$APPCAST"
# --keepParent keeps the .app folder at the top of the archive, which is what Sparkle expects.
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"

if [ -n "${SPARKLE_ED_PRIVATE_KEY:-}" ]; then
    SIGNATURE=$(printf '%s' "$SPARKLE_ED_PRIVATE_KEY" | "$SIGN_UPDATE" --ed-key-file - -p "$ZIP")
else
    SIGNATURE=$("$SIGN_UPDATE" --account "$SPARKLE_KEYCHAIN_ACCOUNT" -p "$ZIP")
fi
[ -n "$SIGNATURE" ] || { echo "Signing the update archive failed." >&2; rm -f "$ZIP"; exit 1; }
LENGTH=$(stat -f %z "$ZIP")
PUBDATE=$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")

cat > "$APPCAST" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
    <channel>
        <title>Snapchat Notify</title>
        <item>
            <title>Version $VERSION</title>
            <link>https://github.com/$REPO/releases/tag/v$VERSION</link>
            <sparkle:version>$BUILD</sparkle:version>
            <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
            <sparkle:minimumSystemVersion>$MIN_OS</sparkle:minimumSystemVersion>
            <pubDate>$PUBDATE</pubDate>
            <description sparkle:format="markdown"><![CDATA[
$NOTES
]]></description>
            <enclosure url="$BASE/$ZIP_NAME" length="$LENGTH" type="application/octet-stream" sparkle:edSignature="$SIGNATURE" />
        </item>
    </channel>
</rss>
EOF
xmllint --noout "$APPCAST"
echo "Wrote $ZIP_NAME ($LENGTH bytes) and appcast.xml for version $VERSION (build $BUILD)."
