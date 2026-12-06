"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");
const core = require("../extension/core.js");

const uuid = "55555555-5555-4555-8555-555555555555";
const firstTime = "2026-01-01T10:00:00.000Z";
const nextTime = "2026-01-01T10:01:00.000Z";
const directory = path.join(__dirname, "../extension");

function startWorker(persisted) {
  let listener;
  const chrome = {
    runtime: {
      id: "extension-id",
      getURL: (file) => `chrome-extension://extension-id/${file}`,
      onMessage: { addListener: (callback) => { listener = callback; } }
    },
    storage: {
      local: {
        get: async (keys) => Object.fromEntries(keys.map((key) => [key, structuredClone(persisted[key])])),
        set: async (values) => Object.assign(persisted, structuredClone(values))
      }
    }
  };
  const context = vm.createContext({ chrome, console: { error() {} }, URL });
  context.importScripts = (...files) => {
    for (const file of files) vm.runInContext(fs.readFileSync(path.join(directory, file), "utf8"), context, { filename: file });
  };
  vm.runInContext(fs.readFileSync(path.join(directory, "worker.js"), "utf8"), context, { filename: "worker.js" });
  return (message, sender) => new Promise((resolve) => listener(message, sender, resolve));
}

test("worker reload keeps target and dedup records while reinitializing health", async () => {
  const persisted = {};
  const app = { id: "extension-id", url: "chrome-extension://extension-id/popup.html" };
  const page = { id: "extension-id", frameId: 0, tab: {}, url: "https://www.snapchat.com/web" };
  let send = startWorker(persisted);
  assert.equal((await send({ kind: "set-target", target: uuid }, app)).ok, true);
  const event = core.eventForChange(
    { uuid, status: "chat", datetime: firstTime },
    { uuid, status: "snap", datetime: nextTime },
    nextTime,
    () => "00000000-0000-4000-8000-000000000001"
  );
  assert.equal((await send({ kind: "rows", uuids: [uuid], events: [event], restored: [] }, page)).ok, true);
  send = startWorker(persisted);
  assert.equal((await send({ kind: "rows", uuids: [uuid], events: [event], restored: [] }, page)).ok, true);
  const result = await send({ kind: "get" }, app);
  assert.equal(result.data.target, uuid);
  const events = result.data.records.filter((record) => record.record_type === "event");
  assert.equal(events.length, 1);
  assert.equal(events[0].is_target, true);
  assert.equal(events[0].status_changed, true);
  assert.equal(events[0].datetime_changed, true);
  assert.equal(result.data.records.filter((record) => record.health === "possible-observation-gap").length, 2);
  assert.equal((await send({ kind: "clear-log" }, page)).ok, false);
  assert.equal((await send({ kind: "clear-log" }, app)).ok, true);
  const cleared = await send({ kind: "get" }, app);
  assert.equal(cleared.data.records.length, 0);
  assert.equal(cleared.data.target, uuid);
  assert.deepEqual(Array.from(cleared.data.observedUuids), [uuid]);
  assert.equal((await send({ kind: "rows", uuids: [], events: [], restored: [] }, { ...page, url: "https://www.snapchat.com/other" })).ok, false);
});

test("diagnostics are opt-in, limited to unknown events, and scrubbed when disabled", async () => {
  const persisted = {};
  const app = { id: "extension-id", url: "chrome-extension://extension-id/popup.html" };
  const page = { id: "extension-id", frameId: 0, tab: {}, url: "https://www.snapchat.com/web" };
  const send = startWorker(persisted);
  const event = core.eventForChange(
    { uuid, status: "chat", datetime: firstTime },
    { uuid, status: "unrecognized", datetime: firstTime, diagnostic_label: "private preview" },
    nextTime, () => "00000000-0000-4000-8000-000000000001"
  );
  assert.equal((await send({ kind: "rows", uuids: [uuid], events: [event], restored: [uuid] }, page)).ok, true);
  let result = await send({ kind: "get" }, app);
  assert.equal(result.data.diagnostic, false);
  assert.equal(result.data.records.some((record) => record.health === "state-restored" && record.contact_uuid === uuid), true);
  assert.equal(JSON.stringify(result.data.records).includes("private preview"), false);
  assert.equal((await send({ kind: "set-diagnostic", enabled: true }, app)).ok, true);
  const second = { ...event, dedup_key: event.dedup_key.replace("000000000001", "000000000002") };
  assert.equal((await send({ kind: "rows", uuids: [uuid], events: [second], restored: [] }, page)).ok, true);
  result = await send({ kind: "get" }, app);
  assert.equal(result.data.records.some((record) => record.diagnostic_label === "private preview"), true);
  assert.equal((await send({ kind: "set-diagnostic", enabled: false }, app)).ok, true);
  result = await send({ kind: "get" }, app);
  assert.equal(result.data.diagnostic, false);
  assert.equal(JSON.stringify(result.data.records).includes("private preview"), false);
  assert.equal((await send({ kind: "rows", uuids: [uuid], events: [{ ...event, diagnostic_label: "x".repeat(41) }], restored: [] }, page)).ok, false);
});
