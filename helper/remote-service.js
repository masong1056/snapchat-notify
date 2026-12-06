"use strict";

const fs = require("node:fs");
const path = require("node:path");
const { Gateway, runtimeId } = require("./remote-gateway");
const { RemoteStore } = require("./remote-store");
const { loadConfig } = require("./config");
const { readNicknames } = require("./contacts");
const { wireNickname } = require("./remote-store");

function monitorHealth(dataDir) {
  try {
    const state = JSON.parse(fs.readFileSync(path.join(dataDir, "monitor-state.json"), "utf8"));
    const text = (value) => (typeof value === "string" && /^[a-z_-]{1,40}$/.test(value) ? value : undefined);
    return { state: text(state.state) ?? "unknown", reason: text(state.reason), updated_at: typeof state.updated_at === "string" ? state.updated_at.slice(0, 40) : undefined };
  } catch { return null; }
}

// Opaque target ids for the owner's confirmed, enabled targets. Never the UUID or the Snapchat name.
function configuredTargets(store, home) {
  try {
    const config = loadConfig(path.join(home, "config.json"));
    if (Array.isArray(config.targets)) {
      return config.targets.map((target) => ({ id: store.targetId(target.uuid), enabled: target.enabled && target.confirmed }));
    }
    return config.targetUuid ? [{ id: store.targetId(config.targetUuid), enabled: config.confirmedTargetUuid === config.targetUuid }] : [];
  } catch { return []; }
}

// Opaque target id -> the nickname the owner gave that person in the app (People page). Read fresh each time, so a
// renamed person is reported under the new name at once. Never the Snapchat name; people without a nickname are
// simply absent, and devices then get no label.
function targetNicknames(store, home, dataDir) {
  try {
    const config = loadConfig(path.join(home, "config.json"));
    const candidates = Array.isArray(config.targets) ? config.targets.map((target) => target.uuid) : config.targetUuid ? [config.targetUuid] : [];
    const found = readNicknames(path.join(dataDir, "contacts.sqlite"), candidates);
    const result = new Map();
    for (const candidate of candidates) {
      const nickname = wireNickname(found.get(candidate));
      if (nickname) result.set(store.targetId(candidate), nickname);
    }
    return result;
  } catch { return new Map(); }
}

// SNAP_REMOTE_TEST_BIND exists so the gateway can be tried without Tailscale. Only loopback is accepted,
// which is not reachable from the network.
function testBindAddress(value) {
  if (value === undefined) return undefined;
  if (value !== "127.0.0.1") throw new Error("SNAP_REMOTE_TEST_BIND may only be 127.0.0.1.");
  return value;
}

async function runService({ home, dataDir, runtimeRoot, log = (line) => console.log(line), env = process.env }) {
  const store = new RemoteStore(path.join(dataDir, "remote"));
  const bind = testBindAddress(env.SNAP_REMOTE_TEST_BIND);
  const gateway = new Gateway({ store, log, runtime: runtimeId(runtimeRoot), health: () => monitorHealth(dataDir),
    targets: () => configuredTargets(store, home), nicknames: () => targetNicknames(store, home, dataDir), ...(bind ? { getAddress: () => bind } : {}) });
  await gateway.start();
  const stop = () => { gateway.stop().finally(() => process.exit(0)); };
  process.once("SIGTERM", stop);
  process.once("SIGINT", stop);
  return gateway;
}

module.exports = { runService, configuredTargets, targetNicknames, monitorHealth, testBindAddress };
