"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const lib = require("../lib");

const uuid = "08a90cb8-21a9-5c6a-ac01-951f7277f002";
const other = "08a90cb8-21a9-5c6a-ac01-951f7277f003";
const config = { targetUuid: uuid, targetName: "Example Sender" };

test("classifies documented notification bodies without accepting arbitrary text", () => {
  for (const [body, type] of Object.entries({
    "Sent you a chat": "chat", "Sent you a snap": "snap",
    "Calling...": "calling", "Missed call": "missed_call", "Typing…": "typing"
  })) assert.equal(lib.classify(body), type);
  assert.equal(lib.classify("constructor"), "unrecognized");
  assert.equal(lib.classify("private content"), "unrecognized");
});

test("matches UUID candidates before display name without persisting either", () => {
  assert.deepEqual(lib.matchTarget({ title: "Someone", uuids: [uuid] }, config), { is_target: true, identity_basis: "uuid-candidate" });
  assert.deepEqual(lib.matchTarget({ title: "Example Sender", uuids: [other] }, config), { is_target: false, identity_basis: "uuid-candidate" });
  assert.deepEqual(lib.matchTarget({ title: "EXAMPLE SENDER", uuids: [] }, config), { is_target: true, identity_basis: "display-name" });
  assert.equal(lib.matchTarget({ title: "Another" }, config).is_target, false);
});

test("matches exactly one enabled target and rejects ambiguous candidate sets", () => {
  const config = require("../config").validateConfig({ targets: [
    { uuid, confirmed: true }, { uuid: other, confirmed: true }
  ] });
  const record = (ids) => lib.notificationRecords({ hook: "page-notification", uuids: ids, body: "sent you a chat" }, config, {});
  assert.equal(record([uuid]).target.uuid, uuid);
  assert.equal(record([other]).target.uuid, other);
  assert.equal(record([uuid, other]).record.is_target, false);
  assert.equal(record([uuid, other]).ambiguous, true);
  assert.equal(record([]).record.is_target, false);
  config.targets[1].enabled = false;
  assert.equal(record([other]).record.is_target, false);
  assert.equal(record([uuid, other]).record.is_target, false);
  assert.equal(record([uuid, other]).ambiguous, true);
});

test("default records redact values; discovery is shape-only and raw is opt-in", () => {
  const payload = {
    hook: "page-notification", title: "Example Sender", body: "Sent you a chat", uuids: [uuid],
    shape: { body: { type: "string", length: 15 }, data: { type: "object" }, "private preview": { type: "string", length: 5 } }
  };
  const result = lib.notificationRecords(payload, config, { discovery: true, raw: false }, "2026-01-01T00:00:00.000Z", "nonce");
  assert.equal(result.record.event_type, "chat");
  assert.equal(result.record.is_target, true);
  assert.equal(result.raw, null);
  assert.deepEqual(result.record.shape, { body: { type: "string", length: 15 }, data: { type: "object" } });
  const serialized = JSON.stringify(result);
  for (const secret of ["Example Sender", "Sent you a chat", uuid, "private preview"]) assert.equal(serialized.includes(secret), false);
  assert.equal(lib.notificationRecords(payload, config, { raw: true }).raw.title, "Example Sender");
  assert.equal(lib.notificationRecords({ ...payload, hook: "arbitrary" }, config, {}), null);
});

test("restricts targets and debugger endpoint to expected local identities", () => {
  assert.equal(lib.allowedTarget({ type: "page", url: "https://www.snapchat.com/web" }), true);
  assert.equal(lib.allowedTarget({ type: "service_worker", url: "https://web.snapchat.com/worker.js" }), true);
  assert.equal(lib.allowedTarget({ type: "page", url: "https://www.snapchat.com.attacker.test/" }), false);
  assert.equal(lib.allowedTarget({ type: "iframe", url: "https://www.snapchat.com/web" }), false);
  assert.equal(lib.allowedOrigin("https://www.snapchat.com"), true);
  assert.equal(lib.allowedOrigin("https://other.example"), false);
  assert.equal(lib.debugWebSocket("ws://127.0.0.1:9222/devtools/browser/abc"), "ws://127.0.0.1:9222/devtools/browser/abc");
  for (const url of ["ws://192.168.1.1:9222/devtools/browser/abc", "ws://localhost:9222/devtools/browser/abc", "ws://127.0.0.1:9223/devtools/browser/abc"]) {
    assert.throws(() => lib.debugWebSocket(url), /Refusing/);
  }
});

test("JSONL appends individual local records with restricted creation permissions", () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "snap-log-test-"));
  const file = path.join(dir, "events.jsonl");
  try {
    fs.writeFileSync(file, "", { mode: 0o644 });
    fs.chmodSync(file, 0o644);
    lib.appendJsonl(file, { record_type: "event", event_type: "chat" });
    lib.appendJsonl(file, { record_type: "health", health: "disconnected" });
    const lines = fs.readFileSync(file, "utf8").trim().split("\n").map(JSON.parse);
    assert.deepEqual(lines.map((item) => item.record_type), ["event", "health"]);
    assert.equal(fs.statSync(file).mode & 0o077, 0);
  } finally {
    fs.unlinkSync(file);
    fs.rmdirSync(dir);
  }
});
