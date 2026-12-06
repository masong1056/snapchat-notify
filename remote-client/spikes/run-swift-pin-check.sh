#!/bin/sh
# Starts the real Node gateway on loopback (no Tailscale needed) and checks that Apple's TLS stack
# accepts its certificate when pinned. Run from anywhere: sh remote-client/spikes/run-swift-pin-check.sh
# Set NODE to use a specific Node binary. Set ARCH=x86_64 to run the Swift check under Rosetta.
set -eu
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
NODE=${NODE:-node}
WORK=$(mktemp -d)
cleanup() { [ -n "${SERVER_PID:-}" ] && kill "$SERVER_PID" 2>/dev/null || true; rm -rf "$WORK"; }
trap cleanup EXIT
PORT=$("$NODE" -e 'const s=require("net").createServer().listen(0,"127.0.0.1",()=>{console.log(s.address().port);s.close()})')
export SNAP_HOME="$WORK/home" SNAP_REMOTE_TEST_BIND=127.0.0.1
mkdir -p "$SNAP_HOME"
"$NODE" "$ROOT/helper/cli.js" remote enable --port "$PORT" >/dev/null
"$NODE" "$ROOT/helper/cli.js" remote serve >"$WORK/serve.log" 2>&1 &
SERVER_PID=$!
for _ in $(seq 1 100); do
  "$NODE" "$ROOT/helper/cli.js" remote status | grep -q "Gateway: listening" && break
  sleep 0.2
done
if [ "${ARCH:-}" = "x86_64" ]; then
  swiftc -O -target x86_64-apple-macos15.0 "$ROOT/remote-client/spikes/swift-pin-check.swift" -o "$WORK/check"
  arch -x86_64 "$WORK/check" "127.0.0.1:$PORT"
else
  swiftc -O "$ROOT/remote-client/spikes/swift-pin-check.swift" -o "$WORK/check"
  "$WORK/check" "127.0.0.1:$PORT"
fi
