"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

test("clearing the log requires explicit in-popup confirmation", async () => {
  const elements = {};
  for (const id of ["version", "diagnostic", "target", "error", "uuids", "records", "save", "refresh", "json", "csv", "clear", "confirm-clear", "confirm-clear-yes", "confirm-clear-no"]) {
    elements[id] = { hidden: id === "confirm-clear", value: "", textContent: "", addEventListener(_type, callback) { this.click = callback; } };
  }
  const calls = [];
  const context = vm.createContext({
    document: { getElementById: (id) => elements[id] },
    chrome: { runtime: { getManifest: () => ({ version: "7.8.9" }), async sendMessage(message) {
      calls.push(message.kind);
      return { ok: true, data: { target: "", observedUuids: [], records: [] } };
    } } }
  });
  vm.runInContext(fs.readFileSync(path.join(__dirname, "../extension/popup.js"), "utf8"), context);
  await new Promise((resolve) => setImmediate(resolve));
  assert.equal(elements.version.textContent, "7.8.9");
  elements.clear.click();
  assert.equal(elements["confirm-clear"].hidden, false);
  assert.equal(calls.includes("clear-log"), false);
  elements["confirm-clear-no"].click();
  assert.equal(elements["confirm-clear"].hidden, true);
  assert.equal(calls.includes("clear-log"), false);
  elements.clear.click();
  await elements["confirm-clear-yes"].click();
  assert.equal(calls.filter((kind) => kind === "clear-log").length, 1);
  assert.equal(elements["confirm-clear"].hidden, true);
});
