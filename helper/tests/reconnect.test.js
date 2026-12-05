"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const { CdpWatcher } = require("../cdp");

test("retries after disconnection and stops after shutdown", async () => {
  const records = [];
  const watcher = new CdpWatcher({ config: {}, options: {}, record: (record) => records.push(record), retryDelay: 0 });
  let attempts = 0;
  watcher.connect = async () => {
    attempts += 1;
    if (attempts === 1) throw new Error("offline");
    watcher.stop();
  };
  await watcher.run();
  assert.equal(attempts, 2);
  assert.equal(records[0].health, "disconnected");
});
