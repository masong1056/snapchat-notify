"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");
const core = require("../extension/core.js");

const uuid = "08a90cb8-21a9-5c6a-ac01-951f7277f002";
const settle = () => new Promise((resolve) => setImmediate(resolve));

test("delivery failure records a gap and rebaselines before further changes", async () => {
  let time = "2026-01-01T10:00:00.000Z";
  let interval;
  let fail = true;
  const messages = [];
  const row = {
    getAttribute: () => `title-${uuid} comma1 status-${uuid}`,
    querySelector(selector) {
      if (selector === `[id="title-${uuid}"]`) return {};
      if (selector === `[id="status-${uuid}"]`) return { textContent: "New Chat" };
      if (selector === "time[datetime]") return { getAttribute: () => time };
      return null;
    }
  };
  const context = vm.createContext({
    SnapMonitor: core,
    location: { origin: "https://www.snapchat.com", pathname: "/web" },
    document: {
      documentElement: {},
      querySelectorAll: () => [row],
      addEventListener() {}
    },
    performance: { getEntriesByType: () => [] },
    MutationObserver: class { observe() {} },
    setInterval: (callback) => { interval = callback; },
    setTimeout: () => 1,
    clearTimeout() {},
    console: { error() {} },
    chrome: { runtime: { async sendMessage(message) {
      messages.push(structuredClone(message));
      if (message.kind === "rows" && message.events.length && fail) {
        fail = false;
        throw new Error("offline");
      }
      return { ok: true };
    } } }
  });
  vm.runInContext(fs.readFileSync(path.join(__dirname, "../extension/content.js"), "utf8"), context);
  await settle();
  time = "2026-01-01T10:01:00.000Z";
  interval();
  await settle();
  time = "2026-01-01T10:02:00.000Z";
  interval();
  await settle();
  assert.equal(messages.filter((message) => message.health === "delivery-failure-gap").length, 1);
  assert.equal(messages.filter((message) => message.health === "baseline-taken").length, 2);
  assert.equal(messages.filter((message) => message.kind === "rows").at(-1).events.length, 0);
  time = "2026-01-01T10:03:00.000Z";
  interval();
  await settle();
  assert.equal(messages.filter((message) => message.kind === "rows").at(-1).events.length, 1);
});
