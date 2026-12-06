"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const vm = require("node:vm");
const { hookSource } = require("../hook");

test("page hooks report notification attempts and preserve original calls", async () => {
  const reports = [];
  class Notification { constructor(title, options) { this.title = title; this.options = options; } }
  class ServiceWorkerRegistration {
    showNotification(title, options) { return Promise.resolve({ receiver: this, title, options }); }
  }
  const context = vm.createContext({
    location: { protocol: "https:", hostname: "www.snapchat.com" },
    document: {}, Notification, ServiceWorkerRegistration,
    __snapNotifyBinding: (value) => reports.push(JSON.parse(value))
  });
  vm.runInContext(hookSource, context);
  const notification = vm.runInContext('new Notification("Example", {body: "Sent you a chat", tag: "55555555-5555-4555-8555-555555555555", data: "11111111-1111-4111-8111-111111111111"})', context);
  assert.equal(notification.title, "Example");
  const registration = new context.ServiceWorkerRegistration();
  const result = await registration.showNotification("Example", { body: "Calling..." });
  assert.equal(result.receiver, registration);
  assert.deepEqual(reports.map((report) => report.hook), ["page-notification", "page-show-notification"]);
  assert.equal(reports[0].uuids[0], "55555555-5555-4555-8555-555555555555");
  assert.deepEqual(reports[0].tagUuids, ["55555555-5555-4555-8555-555555555555"]);
  assert.equal(reports[0].uuids.length, 2);
  vm.runInContext(hookSource, context);
  new context.Notification("Example", { body: "Typing..." });
  assert.equal(reports.length, 3);
});

test("worker hook reports showNotification and ignores non-Snapchat realms", async () => {
  const reports = [];
  class Registration { showNotification() { return Promise.resolve("ok"); } }
  const context = vm.createContext({
    location: { protocol: "https:", hostname: "web.snapchat.com" },
    registration: new Registration(),
    __snapNotifyBinding: (value) => reports.push(JSON.parse(value))
  });
  vm.runInContext(hookSource, context);
  assert.equal(await context.registration.showNotification("Sender", { body: "Missed call" }), "ok");
  assert.equal(reports[0].hook, "worker-show-notification");
  const unrelated = vm.createContext({ location: { protocol: "https:", hostname: "example.com" } });
  assert.equal(vm.runInContext(hookSource, unrelated).length, 0);
});
