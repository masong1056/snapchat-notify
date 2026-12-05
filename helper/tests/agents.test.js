"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { execFileSync } = require("node:child_process");
const { CHROME, definitions, manageAgents } = require("../agents");
const { acquireLock } = require("../lock");

function fixture(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "snap-agent-test-"));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const loaded = new Set();
  const calls = [];
  const run = (args) => {
    calls.push(args);
    if (args[0] === "print") return args[1] === "gui/42" || loaded.has(args[1]);
    if (args[0] === "bootstrap") { loaded.add(`gui/42/${path.basename(args[2], ".plist")}`); return true; }
    if (args[0] === "bootout") { loaded.delete(args[1]); return true; }
    throw new Error("Unexpected launchctl call");
  };
  return { dir, loaded, calls, options: { home: path.join(dir, "Home & space"), repo: path.join(dir, "repo"),
    node: process.execPath, chrome: process.execPath, uid: 42, run, print: () => {} } };
}

test("generates valid per-user agents with absolute, escaped paths and scoped Chrome profile", (t) => {
  const { dir, options } = fixture(t);
  const items = definitions(options);
  assert.match(items[0].content, /Home &amp; space/);
  assert.match(items[0].content, /--remote-debugging-address=127.0.0.1/);
  assert.match(items[0].content, /--user-data-dir=.*SnapChrome/);
  assert.match(items[1].content, /--discovery/);
  for (const [index, item] of items.entries()) {
    assert.match(item.content, /<key>KeepAlive<\/key><true\/>/);
    assert.match(item.content, /<key>ThrottleInterval<\/key><integer>30<\/integer>/);
    if (fs.existsSync("/usr/bin/plutil")) {
      const file = path.join(dir, `${index}.plist`);
      fs.writeFileSync(file, item.content);
      execFileSync("/usr/bin/plutil", ["-lint", "--", file]);
    }
  }
});

test("agent install and uninstall are idempotent and preserve unrelated files", (t) => {
  const { options, loaded } = fixture(t);
  manageAgents("install", options);
  manageAgents("install", options);
  assert.equal(loaded.size, 2);
  const files = definitions(options);
  assert.ok(files.every((item) => fs.existsSync(item.file)));
  manageAgents("uninstall", { ...options, node: "/different/node" });
  manageAgents("uninstall", options);
  assert.equal(loaded.size, 0);
  assert.ok(files.every((item) => !fs.existsSync(item.file)));
  fs.writeFileSync(files[0].file, "unrelated");
  assert.throws(() => manageAgents("install", options), /not owned/);
  assert.equal(fs.readFileSync(files[0].file, "utf8"), "unrelated");
});

test("managed agents keep code separate from private data and record ownership there", (t) => {
  const { dir, options, loaded } = fixture(t);
  const dataHome = path.join(dir, "managed data");
  const managed = { ...options, dataHome };
  const items = definitions(managed);
  assert.match(items[1].content, /<key>SNAP_HOME<\/key>/);
  assert.ok(items[1].content.includes(dataHome));
  assert.ok(items[1].content.includes(path.join(dataHome, "data", "agent-logs")));
  assert.ok(items[1].content.includes(path.join(options.repo, "helper", "cli.js")));
  manageAgents("install", managed);
  assert.ok(fs.existsSync(path.join(dataHome, "data", "agents.json")));
  assert.equal(loaded.size, 2);
  manageAgents("uninstall", managed);
  assert.equal(loaded.size, 0);
  assert.throws(() => definitions({ ...options, dataHome: "relative" }), /directory/);
});

test("profile definitions remain legacy by default and managed profile requires managed paths", (t) => {
  const { options } = fixture(t);
  const root = path.join(options.home, "Library", "Application Support", "SnapchatNotify");
  const managed = { ...options, repo: path.join(root, "runtime"), dataHome: path.join(root, "helper") };
  assert.match(definitions(managed)[0].content, /--user-data-dir=.*SnapChrome/);
  const next = { ...managed, node: path.join(root, "runtime", "node"), chrome: CHROME,
    runtimeHash: "a".repeat(64), profileVersion: "managed" };
  const future = definitions(next);
  assert.ok(future[0].content.includes(`--user-data-dir=${path.join(root, "chrome-profile").replace(/&/g, "&amp;")}`));
  assert.match(future[0].content, /<string>--no-first-run<\/string>\s*<string>--no-default-browser-check<\/string>\s*<string>https:\/\/www\.snapchat\.com\/web<\/string>/);
  assert.doesNotMatch(definitions(managed)[0].content, /--no-first-run|--no-default-browser-check/);
  assert.doesNotMatch(future[0].content, /--enable-crash-reporter|--enable-metrics/);
  assert.ok(future.every((item) => item.content.includes(`<key>SNAP_RUNTIME_SHA256</key><string>${next.runtimeHash}</string>`)));
  assert.throws(() => definitions({ ...options, profileVersion: "managed" }), /Invalid Chrome profile/);
  assert.throws(() => definitions({ ...next, runtimeHash: "invalid" }), /Invalid Chrome profile/);
  assert.throws(() => definitions({ ...next, chrome: "/other/chrome" }), /Invalid Chrome profile/);
  assert.throws(() => definitions({ ...managed, profileVersion: "unexpected" }), /Invalid Chrome profile/);
});

test("modified owned agents and unrelated loaded labels are never removed", (t) => {
  const { options, loaded } = fixture(t);
  manageAgents("install", options);
  const file = definitions(options)[0].file;
  fs.writeFileSync(file, "changed");
  assert.throws(() => manageAgents("uninstall", options), /changed/);
  assert.equal(fs.readFileSync(file, "utf8"), "changed");
  assert.equal(loaded.size, 2);
});

test("only dead valid watcher locks are recovered", (t) => {
  const { dir } = fixture(t);
  const file = path.join(dir, "watch.lock");
  fs.writeFileSync(file, JSON.stringify({ pid: 123, token: "12345678-1234-1234-1234-123456789012" }));
  assert.throws(() => acquireLock(file, () => true), /running/);
  const release = acquireLock(file, () => false);
  assert.equal(JSON.parse(fs.readFileSync(file, "utf8")).pid, process.pid);
  release();
  assert.equal(fs.existsSync(file), false);
  fs.writeFileSync(file, "broken");
  assert.throws(() => acquireLock(file, () => false));
  assert.equal(fs.readFileSync(file, "utf8"), "broken");
});

test("agent runner bounds local logs and discards Chrome output", (t) => {
  const { dir } = fixture(t);
  const runner = path.join(__dirname, "..", "agent-runner.js");
  const prefix = path.join(dir, "logs", "watcher");
  execFileSync(process.execPath, [runner, prefix, "capture", process.execPath, "-e", "process.stdout.write('x'.repeat(800000))"]);
  for (const file of [`${prefix}.log`, `${prefix}.log.1`]) {
    assert.ok(fs.statSync(file).size <= 512 * 1024);
    assert.equal(fs.statSync(file).mode & 0o077, 0);
  }
  const chrome = path.join(dir, "logs", "chrome");
  execFileSync(process.execPath, [runner, chrome, "quiet", process.execPath, "-e", "console.log('private output')"]);
  assert.equal(fs.readFileSync(`${chrome}.log`, "utf8").includes("private output"), false);
});
