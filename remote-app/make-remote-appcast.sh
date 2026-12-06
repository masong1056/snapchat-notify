#!/bin/sh
# Creates the signed update archive and the Sparkle appcast (appcast-remote.xml) for Snapchat Notify Remote.
#
#   SPARKLE_ED_PRIVATE_KEY_REMOTE="<private key>" sh remote-app/make-remote-appcast.sh
#
# Output (in remote-app/build): Snapchat-Notify-Remote-<version>.zip and appcast-remote.xml
#
# This is the Remote app's own copy of app/make-appcast.sh and uses its OWN key
# (SPARKLE_ED_PRIVATE_KEY_REMOTE), never the key of the Snapchat Notify server app. The key is handed to
# sign_update on stdin, so it never appears in a command line or a log. Without the variable the script does
# nothing and exits 0, so the DMG-only release path keeps working.
#
# The script refuses to run while SUPublicEDKey in remote-app/Info.plist is still the placeholder, because an
# app that carries the placeholder cannot verify any update.
#
# Optional environment:
#   APP         path to the built app (default remote-app/build/Snapchat Notify Remote.app)
#   REPO        GitHub repository (default masong1056/snapchat-notify)
#   FEED_BASE   base URL the archive will be served from (default the release download URL for the version)
#   SPARKLE_KEYCHAIN_ACCOUNT   sign with a key in the login keychain instead (local testing only)
#   CHANGELOG   path to the changelog (default CHANGELOG.md at the repository root)
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
OUTPUT="$ROOT/build"
APP="${APP:-$OUTPUT/Snapchat Notify Remote.app}"
REPO="${REPO:-masong1056/snapchat-notify}"
SIGN_UPDATE="${SIGN_UPDATE:-$ROOT/.build/artifacts/sparkle/Sparkle/bin/sign_update}"

if [ -z "${SPARKLE_ED_PRIVATE_KEY_REMOTE:-}" ] && [ -z "${SPARKLE_KEYCHAIN_ACCOUNT:-}" ]; then
    echo "SPARKLE_ED_PRIVATE_KEY_REMOTE is not set: skipping the Remote update archive and appcast. The DMG is unaffected."
    exit 0
fi

[ -d "$APP" ] || { echo "No app at $APP. Run build-remote-app.sh first." >&2; exit 1; }
[ -x "$SIGN_UPDATE" ] || { echo "sign_update not found at $SIGN_UPDATE. Build the app first so SwiftPM fetches Sparkle." >&2; exit 1; }

PLIST="$APP/Contents/Info.plist"
PUBLIC_KEY=$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$PLIST")
case "$PUBLIC_KEY" in
    ''|PLACEHOLDER*) echo "SUPublicEDKey in the Remote app is still the placeholder. Generate the Remote update key and put its public half in remote-app/Info.plist first (docs/RELEASING.md)." >&2; exit 1 ;;
esac
VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")
BUILD=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PLIST")
MIN_OS=$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$PLIST")
case "$VERSION" in ''|*[!0-9.]*) echo "Unexpected app version: $VERSION" >&2; exit 1 ;; esac
case "$BUILD" in ''|*[!0-9]*) echo "CFBundleVersion must be a whole number, found: $BUILD" >&2; exit 1 ;; esac

# Release notes: the CHANGELOG section for this version, as Markdown. A "]]>" would end the CDATA block early.
NOTES=$(sh "$ROOT/../app/changelog-section.sh" "$VERSION" "${CHANGELOG:-$ROOT/../CHANGELOG.md}") || exit 1
NOTES=$(printf '%s\n' "$NOTES" | sed 's/]]>/]]]]><![CDATA[>/g')

BASE="${FEED_BASE:-https://github.com/$REPO/releases/download/v$VERSION}"
ZIP_NAME="Snapchat-Notify-Remote-$VERSION.zip"
ZIP="$OUTPUT/$ZIP_NAME"
APPCAST="$OUTPUT/appcast-remote.xml"

rm -f "$ZIP" "$APPCAST"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"

if [ -n "${SPARKLE_ED_PRIVATE_KEY_REMOTE:-}" ]; then
    SIGNATURE=$(printf '%s' "$SPARKLE_ED_PRIVATE_KEY_REMOTE" | "$SIGN_UPDATE" --ed-key-file - -p "$ZIP") || SIGNATURE=""
else
    SIGNATURE=$("$SIGN_UPDATE" --account "$SPARKLE_KEYCHAIN_ACCOUNT" -p "$ZIP") || SIGNATURE=""
fi
[ -n "$SIGNATURE" ] || { echo "Signing the update archive failed. Check that SPARKLE_ED_PRIVATE_KEY_REMOTE holds the exported private key." >&2; rm -f "$ZIP"; exit 1; }
LENGTH=$(stat -f %z "$ZIP")
PUBDATE=$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")

cat > "$APPCAST" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
    <channel>
        <title>Snapchat Notify Remote</title>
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
echo "Wrote $ZIP_NAME ($LENGTH bytes) and appcast-remote.xml for version $VERSION (build $BUILD)."
