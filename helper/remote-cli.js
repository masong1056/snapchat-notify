"use strict";

const crypto = require("node:crypto");
const path = require("node:path");
const os = require("node:os");
const { RemoteStore } = require("./remote-store");
const { manageRemoteAgent } = require("./remote-agent");
const { tailnetAddress } = require("./remote-gateway");
const { runService, configuredTargets, targetNicknames } = require("./remote-service");
const { shortFingerprint } = require("./remote-cert");
const { DEFAULT_PORT, LIMITS, displayCode } = require("./remote-protocol");

const SUBCOMMANDS = "remote enable [--port N] | disable | status | snapshot | pair-start | pair-cancel | pending | approve <id> | deny <id> | devices | forget <id> | targets | label <target-id> (retired) | install-agent | uninstall-agent | agent-status | serve";

// Remote administration for the owner. Output goes to the owner's own terminal; the gateway process
// (`serve`) prints nothing sensitive because its output is written to a local log file.
async function remoteCommand(args, { storage, codeRoot, env = process.env, print = console.log }) {
  const [action, ...rest] = args;
  const store = new RemoteStore(path.join(storage.data, "remote"));
  const mismatch = () => { throw new Error(`Usage: node helper/cli.js ${SUBCOMMANDS}`); };
  const age = (iso) => (Number.isFinite(Date.parse(iso)) ? Date.now() - Date.parse(iso) : Infinity);
  if (action === "serve" && rest.length === 0) {
    await runService({ home: storage.home, dataDir: storage.data, runtimeRoot: path.dirname(codeRoot), env });
    return "serve";
  }
  if (action === "enable") {
    let port;
    if (rest.length === 2 && rest[0] === "--port" && /^\d{4,5}$/.test(rest[1]) && Number(rest[1]) >= 1024 && Number(rest[1]) <= 65535) port = Number(rest[1]);
    else if (rest.length) mismatch();
    const state = store.enable(port);
    print(`Remote is ON (port ${state.port}). Nothing listens until the gateway agent is installed (remote install-agent) or you run: remote serve`);
    print("It listens only on this Mac's Tailscale address, never on the public internet.");
  } else if (action === "disable" && rest.length === 0) {
    store.disable();
    print("Remote is OFF. The gateway closes its listener and every connected device within a few seconds. Paired devices are kept.");
  } else if (action === "status" && rest.length === 0) {
    const state = store.stateOrOff();
    const identity = store.identity();
    let gateway = store.readJson("status.json", null);
    if (gateway && age(gateway.updated_at) > 20000) gateway = null;
    print(`Remote: ${state.enabled ? "ON" : "OFF"}`);
    print(`Gateway: ${gateway ? gateway.state : "not running"}${gateway?.address ? ` on ${gateway.address}:${gateway.port}` : ""}`);
    print(`Tailscale address: ${tailnetAddress() ?? "none found"}`);
    print(`Server fingerprint: ${identity ? shortFingerprint(identity.fingerprint) : "not created yet"}`);
    print(`Paired devices: ${store.devicesOrEmpty().length}; pending requests: ${store.listPending().length}; connected now: ${gateway?.streams ?? 0}`);
    print(`Pairing code active: ${store.pairing() ? "yes" : "no"}`);
    print(`Forwarded events: ${state.eventTypes.join(", ") || "none"}`);
  } else if (action === "snapshot" && rest.length === 0) {
    // One read-only JSON document for the Remote Devices screen. It never contains keys, request ids beyond
    // an 8-character prefix, or the Snapchat name of anyone who is not a configured target on this Mac.
    const state = store.stateOrOff();
    const identity = store.identity();
    let gateway = store.readJson("status.json", null);
    if (gateway && age(gateway.updated_at) > 20000) gateway = null;
    const seen = store.seen();
    const pairing = store.pairing();
    let targets = [];
    if (state.salt) {
      const { loadConfig } = require("./config");
      const config = loadConfig(path.join(storage.home, "config.json"));
      const names = new Map((config.targets || []).map((target) => [store.targetId(target.uuid), target.displayName]));
      const nicknames = targetNicknames(store, storage.home, storage.data);
      targets = configuredTargets(store, storage.home).map((item) => ({
        id: item.id, enabled: Boolean(item.enabled), nickname: nicknames.get(item.id) ?? null, local_name: names.get(item.id) ?? null }));
    }
    print(JSON.stringify({
      version: 1,
      enabled: Boolean(state.enabled),
      port: state.port,
      gateway: gateway ? { state: String(gateway.state), address: gateway.address ?? null, port: gateway.port ?? null, streams: gateway.streams ?? 0 } : null,
      tailscale_address: tailnetAddress() ?? null,
      fingerprint: identity ? shortFingerprint(identity.fingerprint) : null,
      pairing: pairing ? { code: displayCode(pairing.code), expires_at: new Date(pairing.expiresAt).toISOString() } : null,
      pending: store.listPending().filter((item) => item.status === "pending").map((item) => ({
        id: item.id.slice(0, 8), nickname: item.nickname, hostname: item.hostname, os: item.os, client_version: item.clientVersion })),
      devices: store.devicesOrEmpty().map((device) => ({
        id: device.id.slice(0, 8), nickname: device.nickname, hostname: device.hostname, os: device.os,
        client_version: seen[device.id]?.clientVersion ?? device.clientVersion, last_seen: seen[device.id]?.lastSeen ?? null })),
      targets
    }));
  } else if (action === "pair-start" && rest.length === 0) {
    const state = store.stateOrOff();
    const identity = store.identity();
    if (!state.enabled || !identity) throw new Error("Turn Remote on first: remote enable");
    const session = store.startPairing();
    print(`Pairing code: ${displayCode(session.code)}`);
    print(`Valid for ${LIMITS.pairSeconds / 60} minutes, one use, ${LIMITS.pairAttempts} wrong tries.`);
    print(`Server address: ${tailnetAddress() ?? "(waiting for Tailscale)"}:${state.port}`);
    print(`Server fingerprint: ${shortFingerprint(identity.fingerprint)}`);
    print("Enter the address and code on the other device, check that it shows the same fingerprint, then run: remote pending");
  } else if (action === "pair-cancel" && rest.length === 0) {
    store.clearPairing();
    print("No pairing code is active.");
  } else if (action === "pending" && rest.length === 0) {
    const items = store.listPending();
    if (!items.length) print("No devices are waiting for approval.");
    for (const item of items) {
      print(`${item.id.slice(0, 8)}  ${item.nickname} (${item.hostname}, ${item.os}, client ${item.clientVersion}) ${item.status}`);
    }
  } else if ((action === "approve" || action === "deny") && rest.length === 1) {
    const item = store.findPending(rest[0]);
    if (item.status !== "pending") throw new Error("That request was already answered.");
    const expiresAt = Date.now() + LIMITS.pairSeconds * 1000;
    if (action === "approve") {
      const deviceId = crypto.randomBytes(16).toString("hex");
      store.addDevice({ id: deviceId, publicKey: item.publicKey, nickname: item.nickname, hostname: item.hostname, os: item.os,
        clientVersion: item.clientVersion, createdAt: new Date().toISOString(), pinnedProtocol: item.protocol });
      store.updatePending(item.id, { status: "approved", deviceId, expiresAt });
      print(`Approved ${item.nickname} (${item.hostname}).`);
    } else {
      store.updatePending(item.id, { status: "denied", expiresAt });
      print(`Denied ${item.nickname} (${item.hostname}).`);
    }
  } else if (action === "devices" && rest.length === 0) {
    const seen = store.seen();
    const devices = store.devicesOrEmpty();
    if (!devices.length) print("No paired devices.");
    for (const device of devices) {
      const info = seen[device.id];
      print(`${device.id.slice(0, 8)}  ${device.nickname} (${device.hostname}, ${device.os}, client ${info?.clientVersion ?? device.clientVersion}) ` +
        `last seen ${info?.lastSeen ?? "never"}`);
    }
  } else if (action === "forget" && rest.length === 1) {
    const device = store.removeDevice(rest[0]);
    print(`Forgot ${device.nickname} (${device.hostname}). Its connection is closed within a few seconds and it can no longer connect.`);
  } else if (action === "targets" && rest.length === 0) {
    const state = store.stateOrOff();
    if (!state.salt) throw new Error("Turn Remote on first: remote enable");
    const { loadConfig } = require("./config");
    const config = loadConfig(path.join(storage.home, "config.json"));
    const names = new Map((config.targets || []).map((target) => [store.targetId(target.uuid), target.displayName]));
    const nicknames = targetNicknames(store, storage.home, storage.data);
    for (const item of configuredTargets(store, storage.home)) {
      print(`${item.id}  ${item.enabled ? "active" : "inactive"}  nickname sent: ${nicknames.get(item.id) ?? "(none)"}  [local name: ${names.get(item.id) || "n/a"}]`);
    }
  } else if (action === "label" && rest.length >= 1) {
    // Retired: devices now get the nickname set in the app's People page. Only removal of an old label still works.
    if (rest.length === 1) {
      store.setLabel(rest[0], null);
      print("Old label removed. Devices are told the nickname you give the person in the app's People page.");
    } else {
      print("Labels are no longer set here and nothing was changed. Devices are told the nickname you give the person in the app's People page (or no name if there is none).");
    }
  } else if (["install-agent", "uninstall-agent", "agent-status"].includes(action) && rest.length === 0) {
    manageRemoteAgent({ "install-agent": "install", "uninstall-agent": "uninstall", "agent-status": "status" }[action], {
      home: os.homedir(), repo: path.dirname(codeRoot), node: process.execPath, uid: process.getuid(),
      dataHome: storage.managed ? storage.home : undefined, runtimeHash: env.SNAP_RUNTIME_SHA256, print });
  } else mismatch();
  return action;
}

module.exports = { remoteCommand, SUBCOMMANDS, DEFAULT_PORT };
