"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { Contacts, discoveryState, startDiscovery, stopDiscovery, observeNotification, targetKey } = require("../contacts");
const { CdpWatcher } = require("../cdp");
const { validateConfig } = require("../config");
const { Pipeline } = require("../pipeline");
const { History } = require("../history");

const A = "11111111-1111-4111-8111-111111111111";
const B = "22222222-2222-4222-8222-222222222222";
const C = "33333333-3333-4333-8333-333333333333";
function fixture(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "snap-contacts-"));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  return dir;
}

test("discovery is opt-in, expires, stops, and fails closed on malformed state", (t) => {
  const file = path.join(fixture(t), "discovery.json");
  assert.equal(discoveryState(file, 1000), null);
  startDiscovery(file, 600000, 1000);
  assert.equal(discoveryState(file, 1000).expires, 601000);
  assert.equal(discoveryState(file, 999), null);
  assert.equal(discoveryState(file, 601000), null);
  assert.equal(fs.statSync(file).mode & 0o777, 0o600);
  fs.writeFileSync(file, '{"version":1,"started":1000,"expires":999999999}');
  assert.equal(discoveryState(file, 1001), null);
  fs.writeFileSync(file, "{");
  assert.equal(discoveryState(file, 1001), null);
  stopDiscovery(file);
  assert.equal(discoveryState(file, 1001), null);
  assert.throws(() => startDiscovery(file, 120000));
});

test("discovery records only a single tag-derived candidate and title while enabled", (t) => {
  const dir = fixture(t);
  const state = path.join(dir, "state.json");
  const file = path.join(dir, "contacts.sqlite");
  const payload = { title: "Friend", body: "private-message-body", tagUuids: [B], uuids: [B, C] };
  assert.equal(observeNotification(payload, A, file, state, 30, 1000), false);
  assert.equal(fs.existsSync(file), false);
  startDiscovery(state, 600000, 1000);
  assert.equal(observeNotification({ ...payload, tagUuids: [B, C] }, A, file, state, 30, 1001), true);
  assert.equal(fs.existsSync(file), false);
  assert.equal(observeNotification(payload, A, file, state, 30, 1001), true);
  assert.equal(observeNotification({ ...payload, title: "Current", tagUuids: [A] }, A, file, state, 30, 1002, true), true);
  assert.equal(observeNotification({ ...payload, title: "Wrong tag", tagUuids: [C] }, A, file, state, 30, 1003, true), true);
  assert.equal(observeNotification(payload, A, file, state, 30, 601000), false);
  assert.equal(observeNotification({ ...payload, tagUuids: [A] }, A, file, state, 30, 601000, true), false);
  const contacts = new Contacts(file);
  const list = contacts.list(A, 1002);
  contacts.close();
  assert.equal(list.length, 2);
  assert.equal(list.find((item) => item.selected).displayName, "Current");
  assert.equal(list.find((item) => !item.selected).displayName, "Friend");
  assert.ok(list.every((item) => item.count === 1));
  assert.equal(fs.readFileSync(file).includes(Buffer.from("private-message-body")), false);
  assert.equal(JSON.stringify(list).includes(B), false);
});

test("local contacts retain nicknames and selected tags, flag ambiguity, and securely forget", (t) => {
  const dir = fixture(t);
  const file = path.join(dir, "contacts.sqlite");
  const contacts = new Contacts(file);
  t.after(() => contacts.close());
  const now = Date.parse("2026-01-20T00:00:00.000Z");
  contacts.observe(B, "Alex", now - 20 * 86400000);
  contacts.observe(C, "Alex", now - 1000);
  let list = contacts.list(B, now);
  assert.equal(list.length, 2);
  assert.equal(list[0].duplicateName, true);
  assert.equal(JSON.stringify(list).includes(B), false);
  const first = list.find((item) => item.selected);
  contacts.rename(first.handle, "Friend");
  contacts.observe(B, "Another title", now);
  list = contacts.list(A, now);
  assert.equal(list.find((item) => item.displayName === "Friend").multipleNames, true);
  contacts.prune(A, now + 15 * 86400000);
  assert.deepEqual(contacts.list(A, now + 15 * 86400000).map((item) => item.displayName), ["Friend"]);
  contacts.forget(first.handle);
  assert.deepEqual(contacts.list(A, now), []);
  assert.equal(fs.readFileSync(file).includes(Buffer.from("Friend")), false);
  assert.equal(fs.statSync(file).mode & 0o777, 0o600);
  assert.throws(() => contacts.nicknameCurrent(A, B));
  contacts.nicknameCurrent(A, "Favorite");
  assert.equal(contacts.list(A, now)[0].displayName, "Favorite");
  contacts.labelEvent(A, { nonce: "44444444-4444-4444-8444-444444444444", observed_at: new Date(now).toISOString() });
  const saved = contacts.db.prepare("SELECT name FROM event_labels").get();
  contacts.nicknameCurrent(A, "New name");
  assert.equal(contacts.db.prepare("SELECT name FROM event_labels").get().name, saved.name);
  contacts.forgetAll();
  assert.equal(fs.readFileSync(file).includes(Buffer.from("Favorite")), false);
  const nameOnly = targetKey({ targetUuid: "", targetName: "Legacy target" });
  contacts.nicknameCurrent(nameOnly, "Legacy nickname");
  assert.equal(contacts.list(nameOnly, now)[0].selected, true);
});

test("active discovery suppresses non-target event and raw output without changing target events", () => {
  const events = [], observations = [], order = [];
  const watcher = new CdpWatcher({ config: { targetUuid: A, targetName: "" }, options: { discovery: true, raw: true },
    record: (event, raw) => { events.push({ event, raw }); order.push(event.record_type); },
    observe: (payload, isTarget) => { observations.push([payload.title, Boolean(isTarget)]); order.push("observe"); return true; } });
  watcher.sessions.set("s", { type: "page", contexts: new Map([[1, true]]) });
  const send = (payload) => watcher.handleMessage({ data: JSON.stringify({ method: "Runtime.bindingCalled", sessionId: "s",
    params: { name: "__snapNotifyBinding", executionContextId: 1, payload: JSON.stringify(payload) } }) });
  send({ hook: "page-notification", title: "Friend", body: "Sent you a chat", uuids: [A], tagUuids: [A] });
  send({ hook: "page-notification", title: "Other", body: "Sent you a chat", uuids: [B], tagUuids: [B] });
  assert.deepEqual(observations, [["Friend", true], ["Other", false]]);
  assert.deepEqual(order, ["event", "raw-notification", "observe", "observe"]);
  assert.deepEqual(events.map(({ event, raw }) => [event.record_type, raw]), [["event", undefined], ["raw-notification", true]]);
  assert.equal(events[0].event.event_type, "chat");
  assert.equal(JSON.stringify(events).includes("Other"), false);
});

test("target events survive discovery failures", () => {
  const events = [];
  const watcher = new CdpWatcher({ config: { targetUuid: A, targetName: "" }, options: { discovery: false, raw: false },
    record: (event) => events.push(event), observe: () => { throw new Error("private name"); } });
  watcher.sessions.set("s", { type: "page", contexts: new Map([[1, true]]) });
  watcher.handleMessage({ data: JSON.stringify({ method: "Runtime.bindingCalled", sessionId: "s",
    params: { name: "__snapNotifyBinding", executionContextId: 1, payload: JSON.stringify(
      { hook: "page-notification", title: "Friend", body: "Sent you a chat", uuids: [A], tagUuids: [A] }) } }) });
  assert.equal(events.length, 1);
  assert.equal(events[0].is_target, true);
  assert.equal(watcher.failure, undefined);
});

test("target discovery runs after the action, without storing non-target history or message bodies", async (t) => {
  const dir = fixture(t);
  const state = path.join(dir, "discovery.json");
  const contactsFile = path.join(dir, "contacts.sqlite");
  const database = path.join(dir, "history.sqlite");
  const config = validateConfig({ targetUuid: A, confirmedTargetUuid: A,
    trigger: { enabled: true, dryRun: false, script: "/tmp/example.sh", cooldownSeconds: 0 } });
  const order = [], callbacks = [];
  const pipeline = new Pipeline({ config, log: path.join(dir, "events.jsonl"), rawLog: path.join(dir, "raw.jsonl"),
    database, stateFile: path.join(dir, "triggers.json"), execute: (file, args, options, done) => {
      order.push("action");
      callbacks.push(done);
      return { stdin: null };
    } });
  const watcher = new CdpWatcher({ config, options: { discovery: false, raw: false },
    record: (record, raw) => pipeline.record(record, raw),
    observe: (payload, isTarget = false) => {
      order.push("observe");
      return observeNotification(payload, A, contactsFile, state, 30, Date.now(), isTarget);
    } });
  watcher.sessions.set("s", { type: "page", contexts: new Map([[1, true]]) });
  const send = (id, title) => watcher.handleMessage({ data: JSON.stringify({ method: "Runtime.bindingCalled", sessionId: "s",
    params: { name: "__snapNotifyBinding", executionContextId: 1, payload: JSON.stringify(
      { hook: "page-notification", title, body: "Sent you a chat", uuids: [id], tagUuids: [id] }) } }) });
  startDiscovery(state, 600000);
  send(A, "Current");
  send(B, "Other");
  assert.deepEqual(order, ["action", "observe", "observe"]);
  callbacks[0](null);
  await pipeline.close();
  const contacts = new Contacts(contactsFile);
  assert.equal(contacts.list(A).find((item) => item.selected).displayName, "Current");
  contacts.close();
  const history = new History(database, 30);
  const events = history.list(-1).filter((record) => record.record_type === "event");
  history.close();
  assert.equal(events.length, 1);
  assert.equal(events[0].is_target, true);
  for (const file of [contactsFile, database, path.join(dir, "events.jsonl")]) {
    assert.equal(fs.readFileSync(file).includes(Buffer.from("Sent you a chat")), false);
  }
});
