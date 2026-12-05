"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const { CdpWatcher } = require("../cdp");

test("connects through loopback, observes an allowed page, and records disconnect", async () => {
  const records = [];
  const commands = [];
  let fetchOptions;
  const info = { targetId: "page", type: "page", url: "https://www.snapchat.com/web" };
  class FakeSocket {
    constructor(url) {
      assert.equal(url, "ws://127.0.0.1:9222/devtools/browser/mock");
      this.listeners = {};
      this.readyState = 0;
      setImmediate(() => { this.readyState = 1; this.emit("open", {}); });
    }
    addEventListener(name, callback) { (this.listeners[name] ||= []).push(callback); }
    emit(name, event) { for (const callback of this.listeners[name] || []) callback(event); }
    send(encoded) {
      const message = JSON.parse(encoded);
      commands.push(message);
      let result = {};
      if (message.method === "Target.getTargets") result = { targetInfos: [info] };
      if (message.method === "Target.getTargetInfo") result = { targetInfo: info };
      if (message.method === "Target.attachToTarget") result = { sessionId: "session" };
      if (message.method === "Runtime.evaluate") result = { result: { value:
        message.params.expression.startsWith("document.readyState") ? true : ["page-notification"] } };
      setImmediate(() => {
        if (message.method === "Runtime.enable") this.emit("message", { data: JSON.stringify({
          method: "Runtime.executionContextCreated", sessionId: "session", params: { context: { id: 5, origin: "https://www.snapchat.com" } }
        }) });
        this.emit("message", { data: JSON.stringify({ id: message.id, result }) });
      });
    }
    close() {
      if (this.readyState === 3) return;
      this.readyState = 3;
      this.emit("close", {});
    }
  }
  let now = 0;
  const watcher = new CdpWatcher({
    config: { targetName: "Sender", targetUuid: "" }, options: {}, WebSocketImpl: FakeSocket,
    scanInterval: 10, now: () => { now += 1500; return now; },
    fetchImpl: async (url, options) => {
      assert.equal(url, "http://127.0.0.1:9222/json/version");
      fetchOptions = options;
      return { ok: true, json: async () => ({ webSocketDebuggerUrl: "ws://127.0.0.1:9222/devtools/browser/mock" }) };
    },
    record: (record) => {
      records.push(record);
      if (record.health === "hook-installed") setImmediate(() => {
        watcher.socket.emit("message", { data: JSON.stringify({
          method: "Runtime.bindingCalled", sessionId: "session", params: {
            name: "__snapNotifyBinding", executionContextId: 5,
            payload: JSON.stringify({ hook: "page-notification", title: "Sender", body: "Sent you a snap" })
          }
        }) });
        watcher.stop();
      });
    }
  });
  await watcher.connect();
  assert.equal(fetchOptions.redirect, "error");
  assert.equal(commands.some((message) => message.method === "Page.addScriptToEvaluateOnNewDocument"), true);
  assert.equal(records.find((record) => record.record_type === "event").event_type, "snap");
  assert.equal(records.at(-1).health, "disconnected");
});
