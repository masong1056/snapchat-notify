"use strict";

const path = require("node:path");
const { send, socketPath } = require("./remote-ipc");
const { RemoteStore } = require("./remote-store");
const { FORWARDABLE } = require("./remote-protocol");

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;

const remoteDirectory = (dataDir) => path.join(dataDir, "remote");

// Called by the watcher for events that already passed every existing gate. It reads one small local
// file to see whether Remote is on, hands a minimal message to the gateway over a private Unix socket,
// and swallows every failure: detection, history and the Shortcut trigger never depend on it.
// The message carries only an opaque target id, the event type and times. It never carries the
// Snapchat title, the body, the raw UUID or any command.
function createPublisher({ config, dataDir, sender = send, now = () => Date.now() }) {
  const store = new RemoteStore(remoteDirectory(dataDir));
  let checkedAt = 0;
  let state = null;
  const current = () => {
    if (now() - checkedAt >= 2000) {
      checkedAt = now();
      try { state = store.state(); } catch { state = null; }
    }
    return state;
  };
  return (record, target) => {
    try {
      if (!record || record.record_type !== "event" || record.is_target !== true || record.identity_basis !== "uuid-candidate") return;
      const settings = current();
      if (!settings || !settings.enabled || !settings.salt) return;
      if (!FORWARDABLE.includes(record.event_type) || !settings.eventTypes.includes(record.event_type)) return;
      const multi = Array.isArray(config.targets);
      const confirmed = multi ? Boolean(target && target.enabled && target.confirmed && config.targets.some((item) => item === target)) :
        Boolean(config.targetUuid && config.confirmedTargetUuid === config.targetUuid);
      const uuid = multi ? target?.uuid : config.targetUuid;
      if (!confirmed || typeof uuid !== "string" || !UUID.test(uuid) || typeof record.nonce !== "string" || !UUID.test(record.nonce)) return;
      const message = { id: record.nonce, event: record.event_type, observed_at: record.observed_at, target: store.targetId(uuid) };
      Promise.resolve(sender(socketPath(store.dir), message)).catch(() => {});
    } catch { /* Remote must never affect detection. */ }
  };
}

module.exports = { createPublisher, remoteDirectory };
