"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const { CdpWatcher } = require("../cdp");
const { validateConfig } = require("../config");

test("attaches only to allowed targets and accepts bindings only from allowed contexts", async () => {
  const records = [];
  const commands = [];
  const info = { targetId: "page1", type: "page", url: "https://www.snapchat.com/web" };
  let now = 0;
  const watcher = new CdpWatcher({
    config: { targetName: "Sender", targetUuid: "" }, options: {},
    record: (record) => records.push(record), now: () => now
  });
  watcher.request = async (method, params = {}, sessionId) => {
    commands.push({ method, params, sessionId });
    if (method === "Target.getTargetInfo") return { targetInfo: info };
    if (method === "Target.attachToTarget") return { sessionId: "session1" };
    if (method === "Runtime.evaluate") return { result: { value: params.expression.startsWith("document.readyState") ? true : ["page-notification"] } };
    return {};
  };
  await watcher.consider({ targetId: "other", type: "page", url: "https://example.com" });
  assert.equal(commands.length, 0);
  await watcher.consider(info);
  now = 1500;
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

test("defers injection for loading and error documents, retries after a settled load and gates workers", async () => {
  const commands = [];
  const states = [];
  let now = 0;
  let ready = false;
  let info = { targetId: "page", type: "page", url: "https://www.snapchat.com/web" };
  const worker = { targetId: "worker", type: "service_worker", url: "https://www.snapchat.com/worker.js" };
  const watcher = new CdpWatcher({ config: {}, options: {}, record() {}, now: () => now,
    onState: (healthy, reason) => states.push({ healthy, reason }) });
  watcher.connected = true;
  watcher.request = async (method, params = {}) => {
    commands.push({ method, params });
    if (method === "Target.getTargetInfo") return { targetInfo: params.targetId === "worker" ? worker : info };
    if (method === "Target.attachToTarget") return { sessionId: params.targetId };
    if (method === "Runtime.evaluate") return { result: { value: params.expression.startsWith("document.readyState")
      ? ready : params.expression.includes("document.readyState") ? ["page-notification"] : ["worker-show-notification"] } };
    return {};
  };
  const hookCount = () => commands.filter((c) => c.method === "Page.addScriptToEvaluateOnNewDocument").length;
  const hookEvaluations = () => commands.filter((c) => c.method === "Runtime.evaluate" &&
    !c.params.expression.startsWith("document.readyState")).length;
  await watcher.consider(info);
  await watcher.consider(worker);
  assert.equal(hookCount(), 0);
  assert.equal(hookEvaluations(), 0);
  assert.equal(commands.some((c) => c.method === "Target.attachToTarget" && c.params.targetId === "worker"), false);
  ready = true;
  now = 100;
  await watcher.consider(info);
  now = 1599;
  await watcher.consider(info);
  assert.equal(hookCount(), 0);
  info = { ...info, url: "chrome-error://chromewebdata/" };
  await watcher.consider(info);
  assert.equal(hookEvaluations(), 0);
  info = { ...info, url: "https://www.snapchat.com/web" };
  now = 2000;
  await watcher.consider(info);
  now = 3500;
  await watcher.consider(info);
  assert.equal(hookCount(), 1);
  assert.equal(hookEvaluations(), 1);
  assert.deepEqual(states.at(-1), { healthy: true, reason: "none" });
  await watcher.consider(worker);
  assert.equal(hookEvaluations(), 2);
  watcher.handleMessage({ data: JSON.stringify({ method: "Runtime.executionContextsCleared", sessionId: "page" }) });
  ready = false;
  await watcher.consider(info);
  assert.equal(hookEvaluations(), 2);
  ready = true;
  now = 4000;
  await watcher.consider(info);
  now = 5500;
  await watcher.consider(info);
  assert.equal(hookCount(), 1);
  assert.equal(hookEvaluations(), 3);
  assert.equal(states.at(-1).healthy, true);
});

test("invalidates an in-flight readiness probe when navigation clears its context", async () => {
  const info = { targetId: "page", type: "page", url: "https://www.snapchat.com/web" };
  const commands = [];
  let finishProbe;
  const watcher = new CdpWatcher({ config: {}, options: {}, record() {} });
  watcher.request = async (method, params = {}) => {
    commands.push(method);
    if (method === "Target.getTargetInfo") return { targetInfo: info };
    if (method === "Target.attachToTarget") return { sessionId: "page" };
    if (method === "Runtime.evaluate") return new Promise((resolve) => { finishProbe = resolve; });
    return {};
  };
  const pending = watcher.consider(info);
  while (!finishProbe) await new Promise((resolve) => setImmediate(resolve));
  watcher.handleMessage({ data: JSON.stringify({ method: "Runtime.executionContextsCleared", sessionId: "page" }) });
  finishProbe({ result: { value: true } });
  await pending;
  assert.equal(watcher.targets.get("page").readySince, null);
  assert.equal(commands.includes("Page.addScriptToEvaluateOnNewDocument"), false);
});

test("retries after a readiness probe fails without marking the page healthy", async () => {
  const info = { targetId: "page", type: "page", url: "https://www.snapchat.com/web" };
  const records = [];
  let now = 0;
  let fail = true;
  const watcher = new CdpWatcher({ config: {}, options: {}, record: (item) => records.push(item), now: () => now });
  watcher.connected = true;
  watcher.request = async (method, params = {}) => {
    if (method === "Target.getTargetInfo") return { targetInfo: info };
    if (method === "Target.attachToTarget") return { sessionId: "page" };
    if (method === "Runtime.evaluate") {
      if (fail) { fail = false; throw new Error("private diagnostic should not be logged"); }
      return { result: { value: params.expression.startsWith("document.readyState") ? true : ["page-notification"] } };
    }
    return {};
  };
  await watcher.consider(info);
  assert.equal(watcher.targets.get("page").hookReady, false);
  assert.equal(records.at(-1).health, "hook-install-failed");
  assert.equal(JSON.stringify(records).includes("private diagnostic"), false);
  await watcher.consider(info);
  now = 1500;
  await watcher.consider(info);
  assert.equal(watcher.targets.get("page").hookReady, true);
});

test("eventually attaches a service worker when no Snapchat page is open", async () => {
  const worker = { targetId: "worker", type: "service_worker", url: "https://www.snapchat.com/worker.js" };
  const commands = [];
  let now = 0;
  const watcher = new CdpWatcher({ config: {}, options: {}, record() {}, now: () => now });
  watcher.request = async (method) => {
    commands.push(method);
    if (method === "Target.getTargetInfo") return { targetInfo: worker };
    if (method === "Target.attachToTarget") return { sessionId: "worker" };
    if (method === "Runtime.evaluate") return { result: { value: ["worker-show-notification"] } };
    return {};
  };
  await watcher.consider(worker);
  now = 9999;
  await watcher.consider(worker);
  assert.equal(commands.includes("Target.attachToTarget"), false);
  now = 10000;
  await watcher.consider(worker);
  assert.equal(commands.includes("Target.attachToTarget"), true);
  assert.equal(commands.includes("Runtime.evaluate"), true);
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
