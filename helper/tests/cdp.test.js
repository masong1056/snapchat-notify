"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const { CdpWatcher } = require("../cdp");
const { validateConfig } = require("../config");

test("attaches only to allowed targets and accepts bindings only from allowed contexts", async () => {
  const records = [];
  const commands = [];
  const info = { targetId: "page1", type: "page", url: "https://www.snapchat.com/web" };
  const watcher = new CdpWatcher({
    config: { targetName: "Sender", targetUuid: "" }, options: {},
    record: (record) => records.push(record)
  });
  watcher.request = async (method, params = {}, sessionId) => {
    commands.push({ method, params, sessionId });
    if (method === "Target.getTargetInfo") return { targetInfo: info };
    if (method === "Target.attachToTarget") return { sessionId: "session1" };
    if (method === "Runtime.evaluate") return { result: { value: ["page-notification"] } };
    return {};
  };
  await watcher.consider({ targetId: "other", type: "page", url: "https://example.com" });
  assert.equal(commands.length, 0);
  await watcher.consider(info);
  const attach = commands.find((command) => command.method === "Target.attachToTarget");
  assert.equal(attach.params.flatten, true);
  assert.equal(commands.some((command) => command.method === "Target.setAutoAttach"), false);
  const binding = {
    method: "Runtime.bindingCalled", sessionId: "session1",
    params: { name: "__snapNotifyBinding", executionContextId: 1, payload: JSON.stringify({ hook: "page-notification", title: "Sender", body: "Sent you a chat" }) }
  };
  watcher.handleMessage({ data: JSON.stringify(binding) });
  assert.equal(records.some((record) => record.record_type === "event"), false);
  watcher.handleMessage({ data: JSON.stringify({ method: "Runtime.executionContextCreated", sessionId: "session1", params: { context: { id: 1, origin: "https://www.snapchat.com" } } }) });
  watcher.handleMessage({ data: JSON.stringify(binding) });
  const event = records.find((record) => record.record_type === "event");
  assert.equal(event.event_type, "chat");
  assert.equal(event.is_target, true);
  assert.equal(JSON.stringify(event).includes("Sender"), false);
  await watcher.consider({ ...info, url: "https://example.com" });
  assert.equal(commands.some((command) => command.method === "Target.detachFromTarget"), true);
  assert.equal(watcher.sessions.size, 0);
});

test("notification title is passed separately only for eligible Shortcut input", () => {
  const uuid = "11111111-1111-4111-8111-111111111111";
  const config = validateConfig({ targetUuid: uuid, confirmedTargetUuid: uuid,
    trigger: { enabled: true, dryRun: false, shortcut: "Example", shortcutInputFields: ["sender"] } });
  const calls = [];
  const watcher = new CdpWatcher({ config, options: {}, record: (...args) => calls.push(args) });
  watcher.sessions.set("session", { type: "page", contexts: new Map([[1, true]]) });
  const report = (uuids) => watcher.handleMessage({ data: JSON.stringify({
    method: "Runtime.bindingCalled", sessionId: "session",
    params: { name: "__snapNotifyBinding", executionContextId: 1,
      payload: JSON.stringify({ hook: "page-notification", title: "Avery", body: "Sent you a snap", uuids }) }
  }) });
  report([uuid]);
  assert.equal(calls[0][2], "Avery");
  assert.equal(JSON.stringify(calls[0][0]).includes("Avery"), false);
  report([]);
  assert.equal(calls[1][2], undefined);
  config.trigger.dryRun = true;
  report([uuid]);
  assert.equal(calls[2][2], undefined);
});

test("rechecks target origin immediately after attach before installing hooks", async () => {
  const commands = [];
  const info = { targetId: "page1", type: "page", url: "https://www.snapchat.com/web" };
  let queries = 0;
  const watcher = new CdpWatcher({ config: {}, options: {}, record() {} });
  watcher.request = async (method) => {
    commands.push(method);
    if (method === "Target.getTargetInfo") return { targetInfo: ++queries === 1 ? info : { ...info, url: "https://example.com" } };
    if (method === "Target.attachToTarget") return { sessionId: "session1" };
    return {};
  };
  await watcher.consider(info);
  assert.equal(commands.includes("Target.detachFromTarget"), true);
  assert.equal(commands.includes("Runtime.enable"), false);
});
