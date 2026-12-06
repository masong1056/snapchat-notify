# Remote gateway (Phase 1, preview, off by default)

The Remote gateway lets **other devices you own on your own Tailscale network** hear about activity from your confirmed People, so a client on another computer can later react to it. Phase 1 contains only the **server side** and a command-line way to manage it. There is **no client app and no Remote Devices screen yet** (those are Phase 2 and later), so today you can pair and test it only with a hand-made client such as the one in the Node tests.

> **Runtime update needed.** Remote lives in the helper (Node) code, so an existing install gets it only after **Diagnostics → Preview runtime update…** (Advanced mode) in a build that bundles it. The Swift app itself did not change. Nothing in Phase 1 is visible in the app.

Nothing is sent and nothing listens unless **you** turn it on. Detection, history and Shortcuts behave exactly as before; Remote receives a copy of each qualifying event and any failure in it is swallowed so it can never affect them.

## What it does

* A separate background process (the **gateway**, its own LaunchAgent `com.snapchat-notify.remote`) listens for HTTPS connections **only on this Mac's Tailscale address** (100.64.0.0/10). It never binds to `0.0.0.0`, a LAN address or `localhost`, and never uses Tailscale Funnel. If Tailscale is not running it waits and retries.
* The watcher hands the gateway each qualifying event over a **private Unix socket** (permissions 0600, in your own data folder). The gateway forwards it to connected devices over **Server-Sent Events** (a long-lived HTTPS response).
* Each device has its **own Ed25519 key**. Every request is signed; the server stores only public keys.
* Pairing needs a short-lived **code** you read on this Mac **and** your **approval** on this Mac. **Forget Device** removes a device and closes its connection within seconds.

## What is sent, and what is never sent

An event contains only: a random event id, the activity type (`chat`, `snap`, `calling` or `missed_call`), the time it was observed, a **random opaque target id** (derived from the person with a private per-install salt, so it cannot be reversed or matched to anyone) and, optionally, a **label you typed yourself** (`remote label`). Typing indicators are not forwarded.

Never sent: the Snapchat display name or title, the person's identifier, message text, **any command, Shortcut name or script path**, or anything from history. The server does not tell devices what to run; a device only runs what its own owner configured locally.

## Turning it on and testing (manual steps)

Every command below is one line to run in Terminal from the app's `helper` folder, or with the bundled runtime. Where it says Air, Pro or VM, use that machine.

**Air / Pro / VM: check what is going on (safe, changes nothing).**

```sh
node helper/cli.js remote status
```

**Air / Pro / VM: turn Remote on (still nothing listens until the agent runs).**

```sh
node helper/cli.js remote enable
```

**Air / Pro: install the gateway agent (needs Tailscale signed in on that Mac).**

```sh
node helper/cli.js remote install-agent
```

**Air / Pro / VM: start a pairing code (valid 5 minutes, one use, 5 wrong tries).**

```sh
node helper/cli.js remote pair-start
```

**Air / Pro / VM: after the other device submits the code, list and approve it.**

```sh
node helper/cli.js remote pending
```

```sh
node helper/cli.js remote approve <id>
```

**Air / Pro / VM: list or forget devices.**

```sh
node helper/cli.js remote devices
```

```sh
node helper/cli.js remote forget <id>
```

**Air / Pro / VM: name a person with a label you choose (list ids first).**

```sh
node helper/cli.js remote targets
```

```sh
node helper/cli.js remote label <target-id> Best friend
```

**Air / Pro: turn everything off again.**

```sh
node helper/cli.js remote disable
```

```sh
node helper/cli.js remote uninstall-agent
```

**VM (or any Mac without Tailscale): run the gateway in the foreground on loopback only for testing.** `SNAP_REMOTE_TEST_BIND=127.0.0.1` is honoured only for exactly that address and exposes nothing beyond the machine itself.

```sh
SNAP_REMOTE_TEST_BIND=127.0.0.1 node helper/cli.js remote serve
```

Without `SNAP_HOME` set, data is under `helper/data/remote/` (or the app's managed folder when the runtime is managed).

## Protocol summary (version 1)

* `GET /v1/hello` (no auth): `{product, protocol_min, protocol_max, capabilities}`.
* `POST /v1/pair`, `POST /v1/pair/status`: pairing (below).
* Signed requests: `GET /v1/events` (SSE), `GET /v1/summary`, `POST /v1/status`, `DELETE /v1/device` (a device can remove only itself).
* Signing headers: `X-Device`, `X-Time` (±120 s), `X-Nonce` (single use for 5 minutes), `X-Signature`, optional `X-Protocol-Min` / `X-Protocol-Max`. The signed string covers the method, path, time, nonce, SHA-256 of the body **and the server certificate fingerprint**.
* TLS 1.3 only. The certificate is self-signed and **pinned** by fingerprint at pairing; there is no certificate authority or Internet lookup.
* **Pairing:** the client sends its public key with `proof = HMAC(PBKDF2(code, "snapchat-notify-pair-v1|" + server fingerprint), "pair|" + publicKey)`. Because the proof includes the fingerprint the client saw, a man in the middle with another certificate fails. The code is destroyed after one success or the fifth wrong try, or after 5 minutes. A correct proof only creates a **pending** request; nothing is trusted until you approve on this Mac.
* **Version negotiation:** the server picks the highest version both sides support. A client that is too old gets `426 upgrade-required`; one that needs a newer server gets `409 server-update-required`. The product version is not part of the protocol, so a coordinated app version number is a Phase 2 item.
* Limits: bodies 16 KB, headers 8 KB, 20 devices, 5 pending requests, authentication failures limited to 10 per minute per address, 10 events per 10 seconds per device, one stream per device (a new connection replaces the old one).

## Findings from the two spikes

**(b) Certificate from Node alone: works.** `helper/remote-cert.js` builds a standard self-signed ECDSA P-256 X.509 certificate by hand-writing the DER bytes with Node built-ins only (no `openssl` program, no dependency). Verified here: macOS `openssl x509 -text` parses it (X.509 v3, ecdsa-with-SHA256, not a CA, server-auth), Node's `X509Certificate` verifies its signature and key match, and a TLS 1.3 handshake plus pinned-fingerprint check succeeds on loopback. **Phase 2 update:** the Go client core (`remote-client/`, Go 1.27, TLS 1.3) and Apple's URLSession/Security (`remote-client/spikes/run-swift-pin-check.sh`) both accept it when pinned, on arm64 and x86_64 (Rosetta), and both refuse a wrong pin. Still **not verified**: Go on real Windows/Linux machines (only cross-compiled).

**(a) Do calls and typing carry the person's id? Probably, but only live traffic can confirm.** The existing page hook extracts identifiers from every notification's `tag` and `data` the same way regardless of type, and the original observations (see [`FEASIBILITY.md`](FEASIBILITY.md)) recorded typing, chat, snap, calling and missed-call notifications arriving with a matching identifier. Those observations were made by the owner on real traffic; this change did **not** re-verify them (no real Snapchat traffic was available while building it, and nothing was read from real data). If a type ever arrives without an identifier it is not attributed and therefore not forwarded.

## Not verified in Phase 1

* A real Tailscale network: the tailnet address is found by scanning for an address in 100.64.0.0/10; real interface behaviour is untested. IPv6 tailnet addresses are not used.
* Loading the gateway LaunchAgent on a real Mac (tested only with a stand-in for `launchctl`).
* Live Snapchat events flowing end to end.
* Any non-macOS client.
