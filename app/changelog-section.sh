#!/bin/sh
# Prints the CHANGELOG section for one version (the text under "## <version>", without the heading).
#
#   sh app/changelog-section.sh 1.1.0 [path/to/CHANGELOG.md]
#
# Used by make-appcast.sh for the release notes in the update window, and by the release workflow to stop
# early when a version has no notes. Exits 1 with a clear message if the section is missing or empty.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
VERSION="${1:-}"
FILE="${2:-${CHANGELOG:-$ROOT/../CHANGELOG.md}}"

case "$VERSION" in ''|*[!0-9.]*) echo "Usage: changelog-section.sh <version> [CHANGELOG.md]" >&2; exit 1 ;; esac
[ -f "$FILE" ] || { echo "CHANGELOG not found at $FILE." >&2; exit 1; }

SECTION=$(awk -v version="$VERSION" '
    /^## / {
        if (found) exit
        heading = substr($0, 4)
        sub(/[[:space:]].*$/, "", heading)
        if (heading == version) { found = 1 }
        next
    }
    found { print }
' "$FILE")

# Trim leading and trailing blank lines; an empty result means there are no notes.
SECTION=$(printf '%s\n' "$SECTION" | awk 'NF { started = 1 } started { lines[++n] = $0 } END { while (n > 0 && lines[n] ~ /^[[:space:]]*$/) n--; for (i = 1; i <= n; i++) print lines[i] }')
if [ -z "$SECTION" ]; then
    echo "CHANGELOG.md has no notes under a \"## $VERSION\" heading. Add that section before releasing $VERSION." >&2
    exit 1
fi
printf '%s\n' "$SECTION"
