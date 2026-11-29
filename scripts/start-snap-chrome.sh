#!/bin/sh
set -eu

chrome="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
if [ ! -x "$chrome" ]; then
  echo "Google Chrome was not found at $chrome" >&2
  exit 1
fi

exec "$chrome" --remote-debugging-address=127.0.0.1 --remote-debugging-port=9222 \
  --user-data-dir="$HOME/SnapChrome" "https://www.snapchat.com/web"
