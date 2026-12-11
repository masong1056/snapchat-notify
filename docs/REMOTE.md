# Remote gateway (Phase 1, preview, off by default)

The Remote gateway lets **other devices you own on your own Tailscale network** hear about activity from your confirmed People, so a client on another computer can later react to it. Phase 1 contains only the **server side** and a command-line way to manage it. The app now has an **Advanced-mode Remote Devices page** (see below) for turning Remote on and managing devices. The client apps are separate work (the Go core in `remote-client/` and the macOS Remote app); until you have one, you can pair and test only with a hand-made client such as the one in the Node tests.

> **Runtime update needed.** Remote lives in the helper (Node) code, so an existing install gets it only after a runtime update: from 1.3.3 the app does this by itself on the first launch of a new build, and before that (or if the automatic attempt failed) it is **Diagnostics → Preview runtime update…** (Advanced mode). The Remote Devices page (below) is part of the app, but it can only manage Remote once the runtime includes the `snapshot` and `pair-cancel` commands.

> **Windows and Linux: coming later (not available yet).** Snapchat Notify Remote is available for macOS only for now. No date is promised.

Nothing is sent and nothing listens unless **you** turn it on. Detection, history and Shortcuts behave exactly as before; Remote receives a copy of each qualifying event and any failure in it is swallowed so it can never affect them.

## What it does

* A separate background process (the **gateway**, its own LaunchAgent `com.snapchat-notify.remote`) listens for HTTPS connections **only on this Mac's Tailscale address** (100.64.0.0/10). It never binds to `0.0.0.0`, a LAN address or `localhost`, and never uses Tailscale Funnel. If Tailscale is not running it waits and retries.
* The watcher hands the gateway each qualifying event over a **private Unix socket** (permissions 0600, in your own data folder). The gateway forwards it to connected devices over **Server-Sent Events** (a long-lived HTTPS response).
* Each device has its **own Ed25519 key**. Every request is signed; the server stores only public keys. On a Mac the Remote app keeps the device's private key in the login Keychain (earlier versions kept a private file and it is moved in automatically; see the [Remote app README](../remote-app/README.md)).
* Pairing needs a short-lived **code** you read on this Mac **and** your **approval** on this Mac. **Forget Device** removes a device and closes its connection within seconds.

## What is sent, and what is never sent

An event contains only: a random event id, the activity type (`chat`, `snap`, `calling` or `missed_call`), the time it was observed, a **random opaque target id** (derived from the person with a private per-install salt, so it cannot be reversed or matched to anyone) and, optionally, a **label that is the nickname you gave that person on the People page** (never the Snapchat name; no nickname means no label). Typing indicators are not forwarded.

Never sent: the Snapchat display name or title, the person's identifier, message text, **any command, Shortcut name or script path**, or anything from history. The server does not tell devices what to run; a device only runs what its own owner configured locally.

## The Remote Devices page (Advanced mode)

Switch to **Advanced mode**, then open **Remote Devices** in the sidebar (or press ⌘6). Simple mode never shows it. Remote starts **off**.

- **Allow remote devices:** the master switch. Turning it on asks for confirmation, stores the setting and loads a separate background agent (`com.snapchat-notify.remote`). Turning it off unloads the agent and clears any pairing code.
- **Status:** says whether the gateway is listening, waiting for a Tailscale address, or has a problem, with the address and the certificate fingerprint a new device should show you.
- **Add a device:** shows a one-time pairing code with a countdown. It is shown only here and never written to a log. You can cancel it early.
- **Waiting for your approval:** a device that entered the code appears here; you choose Approve or Deny.
- **Paired devices:** each device with its last-seen time, and **Forget** (or **Forget all**) to revoke it at once.
- **Labels:** the text a device sees for each of your confirmed People is the nickname you typed for them on the People page, never the Snapchat name. It is read fresh for every event, so renaming someone there changes what devices see from the next event on. A person with no nickname is sent with no label (devices see only the anonymous target id). The old `remote label` step is retired: it no longer sets anything, and any label saved with it earlier is ignored. Nicknames longer than 64 bytes are cut to fit.
- **Restart Remote:** reloads the gateway. Use it after a runtime update, because only the two older agents are rewritten by a runtime update; the Remote agent keeps running the helper code it started with until restarted.

The page talks to the helper through two small read-only/limited commands added in this phase: `remote snapshot` (one JSON document with no tokens or keys) and `remote pair-cancel`. It runs the helper with no shell, a 30-second limit and output size limits, and shows only fixed wording for errors, never the helper's own text. **Uninstalling app data** now also stops and removes the Remote agent first.

**Needs a runtime update** for the helper commands; the page itself ships with the app. On an old runtime the page says so instead of failing.

**Not verified yet:** the page has not been checked on a real Mac with Tailscale, and the Remote agent has not been loaded by launchd on a real Mac (tests use a stand-in).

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

**Air / Pro / VM: see what each person is sent to devices as.** Give the person a nickname on the People page first; there is nothing to set here.

```sh
node helper/cli.js remote targets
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
