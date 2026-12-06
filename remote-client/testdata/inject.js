"use strict";
// Test helper: hands one event to a running gateway over its private socket, exactly as the watcher does.
const path = require("node:path");
const { send, socketPath } = require("../../helper/remote-ipc");

const [dir, id, event, target] = process.argv.slice(2);
send(socketPath(path.join(dir, "data", "remote")), { id, event, observed_at: new Date().toISOString(), target })
  .then(() => process.exit(0), (error) => { console.error(error.message); process.exit(1); });
