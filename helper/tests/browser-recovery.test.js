"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const crypto = require("node:crypto");
const { CdpWatcher } = require("../cdp");
const { BrowserRecovery, moveCaches, readState } = require("../browser-recovery");

const LABEL = "com.snapchat-notify.chrome";

function install({ owned = true } = {}) {
  const userHome = fs.mkdtempSync(path.join(os.tmpdir(), "snap-recovery-"));
  const root = path.join(userHome, "Library", "Application Support", "SnapchatNotify");
  const home = path.join(root, "helper");
  const data = path.join(home, "data");
  const profile = path.join(root, "chrome-profile");
  fs.mkdirSync(data, { recursive: true });
  fs.mkdirSync(path.join(userHome, "Library", "LaunchAgents"), { recursive: true });
  for (const dir of ["Service Worker", "GPUCache", "Code Cache", "Cache", "Network", "Local Storage", "IndexedDB"]) {
    fs.mkdirSync(path.join(profile, "Default", dir), { recursive: true });
    fs.writeFileSync(path.join(profile, "Default", dir, "file"), dir);
  }
  for (const dir of ["GrShaderCache", "ShaderCache"]) {
    fs.mkdirSync(path.join(profile, dir), { recursive: true });
    fs.writeFileSync(path.join(profile, dir, "file"), dir);
  }
  fs.writeFileSync(path.join(profile, "Default", "Preferences"), "{}");
  fs.writeFileSync(path.join(profile, "Default", "Network", "Cookies"), "cookie");
  const plist = path.join(userHome, "Library", "LaunchAgents", `${LABEL}.plist`);
  const content = `<string>--user-data-dir=${profile}</string>`;
  fs.writeFileSync(plist, content);
  const hash = crypto.createHash("sha256").update(owned ? content : "other").digest("hex");
  fs.writeFileSync(path.join(data, "agents.json"), JSON.stringify({ version: 1, items: [{ label: LABEL, file: plist, hash }] }));
  return { userHome, root, profile, storage: { home, data, managed: true } };
}

function recovery(fixture, overrides = {}) {
  const calls = [];
  let clock = 1_000_000;
  const instance = new BrowserRecovery({
    storage: fixture.storage, userHome: fixture.userHome, uid: 501, log: () => {}, now: () => clock,
    run: (args) => { calls.push(args); return true; }, isStopped: async () => true, sleep: async () => { clock += 500; },
    stopWaitMs: 2000, ...overrides
  });
  return { instance, calls, advance: (ms) => { clock += ms; } };
}

const exists = (...parts) => fs.existsSync(path.join(...parts));

test("first crash only reloads; the second moves only cache folders into a backup and restarts Chrome", async () => {
  const fixture = install();
  let reloads = 0;
  const { instance, calls, advance } = recovery(fixture, { reload: async () => { reloads += 1; return true; } });
  assert.equal(await instance.onCrash(), "reloaded");
  assert.equal(reloads, 1);
  assert.equal(calls.length, 0);
  assert.ok(exists(fixture.profile, "Default", "Service Worker"));
  advance(60000);
  assert.equal(await instance.onCrash(), "ok");
  assert.deepEqual(calls, [["bootout", `gui/501/${LABEL}`],
    ["bootstrap", "gui/501", path.join(fixture.userHome, "Library", "LaunchAgents", `${LABEL}.plist`)]]);
  for (const name of ["Service Worker", "GPUCache", "Code Cache", "Cache"]) assert.ok(!exists(fixture.profile, "Default", name), name);
  for (const name of ["GrShaderCache", "ShaderCache"]) assert.ok(!exists(fixture.profile, name), name);
  for (const name of ["Network", "Local Storage", "IndexedDB", "Preferences"]) assert.ok(exists(fixture.profile, "Default", name), name);
  assert.equal(fs.readFileSync(path.join(fixture.profile, "Default", "Network", "Cookies"), "utf8"), "cookie");
  const [backup] = fs.readdirSync(path.join(fixture.root, "cache-backups"));
  assert.equal(fs.readFileSync(path.join(fixture.root, "cache-backups", backup, "Default", "Service Worker", "file"), "utf8"), "Service Worker");
  assert.ok(exists(fixture.root, "cache-backups", backup, "profile", "ShaderCache", "file"));
  const state = readState(path.join(fixture.storage.data, "browser-recovery.json"));
  assert.equal(state.status, "recovered");
  assert.equal(state.moved, 6);
  assert.ok(!JSON.stringify(state).includes(fixture.userHome));
});

test("crashes more than ten minutes apart only reload", async () => {
  const fixture = install();
  const { instance, calls, advance } = recovery(fixture);
  await instance.onCrash();
  advance(11 * 60 * 1000);
  assert.equal(await instance.onCrash(), "reloaded");
  assert.equal(calls.length, 0);
});

test("recovery is rate limited and recorded, and the loop does not move more folders", async () => {
  const fixture = install();
  const { instance, calls, advance } = recovery(fixture);
  await instance.onCrash();
  advance(1000);
  assert.equal(await instance.recover(), "ok");
  fs.mkdirSync(path.join(fixture.profile, "Default", "GPUCache"));
  calls.length = 0;
  advance(1000);
  await instance.onCrash();
  advance(1000);
  assert.equal(await instance.onCrash(), "rate-limited");
  assert.equal(calls.length, 0);
  assert.ok(exists(fixture.profile, "Default", "GPUCache"));
  const state = readState(path.join(fixture.storage.data, "browser-recovery.json"));
  assert.equal(state.status, "failed");
  assert.equal(state.code, "rate-limited");
  advance(31 * 60 * 1000);
  assert.equal(await instance.recover(), "ok");
});

test("an unowned agent or a legacy layout is never touched", async () => {
  const fixture = install({ owned: false });
  const { instance, calls } = recovery(fixture);
  assert.equal(await instance.recover(), "not-owned");
  assert.equal(calls.length, 0);
  assert.ok(exists(fixture.profile, "Default", "Service Worker"));
  const legacy = install();
  const second = recovery(legacy, { storage: { ...legacy.storage, managed: false } });
  assert.equal(await second.instance.recover(), "not-managed");
  assert.equal(second.calls.length, 0);
  assert.ok(exists(legacy.profile, "Default", "Service Worker"));
});

test("nothing is moved while Chrome is still running, and a failed stop leaves caches alone", async () => {
  const fixture = install();
  const running = recovery(fixture, { isStopped: async () => false });
  assert.equal(await running.instance.recover(), "still-running");
  assert.ok(exists(fixture.profile, "Default", "Service Worker"));
  assert.ok(!running.calls.some((call) => call[0] === "bootstrap"));
  const other = install();
  const failing = recovery(other, { run: () => false });
  assert.equal(await failing.instance.recover(), "stop-failed");
  assert.ok(exists(other.profile, "Default", "Service Worker"));
  assert.equal(readState(path.join(other.storage.data, "browser-recovery.json")).status, "failed");
});

test("a failed start is reported", async () => {
  const fixture = install();
  const { instance } = recovery(fixture, { run: (args) => args[0] === "bootout" });
  assert.equal(await instance.recover(), "start-failed");
  assert.equal(readState(path.join(fixture.storage.data, "browser-recovery.json")).code, "start-failed");
});

test("symlinked cache folders are left alone and missing folders are skipped", () => {
  const fixture = install();
  fs.rmSync(path.join(fixture.profile, "Default", "Cache"), { recursive: true });
  const elsewhere = fs.mkdtempSync(path.join(os.tmpdir(), "snap-elsewhere-"));
  fs.symlinkSync(elsewhere, path.join(fixture.profile, "Default", "Cache"));
  assert.equal(moveCaches({ root: fixture.root }), 5);
  assert.ok(fs.lstatSync(path.join(fixture.profile, "Default", "Cache")).isSymbolicLink());
  assert.ok(fs.existsSync(elsewhere));
});

test("a failed move is rolled back", () => {
  const fixture = install();
  const original = fs.renameSync;
  let count = 0;
  fs.renameSync = (...args) => {
    count += 1;
    if (count === 3) throw new Error("disk");
    return original(...args);
  };
  try { assert.throws(() => moveCaches({ root: fixture.root }), /disk/); } finally { fs.renameSync = original; }
  for (const name of ["Service Worker", "GPUCache", "Code Cache", "Cache"]) assert.ok(exists(fixture.profile, "Default", name), name);
});

test("watcher reports a crash of the Snapchat page once, from either CDP event", () => {
  const records = [];
  let crashes = 0;
  let clock = 0;
  const watcher = new CdpWatcher({ config: {}, options: {}, record: (record) => records.push(record), now: () => clock,
    onCrash: () => { crashes += 1; } });
  watcher.pageIds.add("page-1");
  watcher.targets.set("page-1", { info: { type: "page" }, sessionId: "s1" });
  watcher.sessions.set("s1", { targetId: "page-1", type: "page", contexts: new Map() });
  watcher.handleMessage({ data: JSON.stringify({ method: "Target.targetCrashed", params: { targetId: "page-1", status: "crashed", errorCode: 5 } }) });
  watcher.handleMessage({ data: JSON.stringify({ method: "Inspector.targetCrashed", sessionId: "s1", params: {} }) });
  assert.equal(crashes, 1);
  clock = 5000;
  watcher.handleMessage({ data: JSON.stringify({ method: "Inspector.targetCrashed", sessionId: "s1", params: {} }) });
  assert.equal(crashes, 2);
  watcher.handleMessage({ data: JSON.stringify({ method: "Target.targetCrashed", params: { targetId: "worker-1" } }) });
  assert.equal(crashes, 2);
  assert.equal(records.filter((record) => record.health === "page-crashed").length, 2);
});

test("reloadPage reloads the attached Snapchat tab and reports failure", async () => {
  const watcher = new CdpWatcher({ config: {}, options: {}, record: () => {} });
  assert.equal(await watcher.reloadPage(), false);
  const sent = [];
  watcher.pageIds.add("page-1");
  watcher.targets.set("page-1", { info: { type: "page" }, sessionId: "s1" });
  watcher.request = async (method, params, session) => { sent.push([method, session]); return {}; };
  assert.equal(await watcher.reloadPage(), true);
  assert.deepEqual(sent, [["Page.reload", "s1"]]);
  watcher.request = async () => { throw new Error("gone"); };
  assert.equal(await watcher.reloadPage(), false);
});
