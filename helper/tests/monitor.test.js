"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { PassThrough } = require("node:stream");
const { GapMonitor, readState, statusFromState } = require("../monitor");
const { validateConfig } = require("../config");
const { History } = require("../history");
const { CdpWatcher, appPage } = require("../cdp");
const { Pipeline } = require("../pipeline");

const uuid = "55555555-5555-4555-8555-555555555555";
function fixture(t, options = {}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "snap-monitor-test-"));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  let time = Date.now();
  const records = [];
  const config = validateConfig({ targetUuid: uuid, monitor: options }).monitor;
  const file = path.join(dir, "monitor.json");
  return { dir, file, config, records, now: () => time, advance: (ms) => { time += ms; },
    record: (record) => records.push(record) };
}

test("tracks short gaps, threshold, recovery, durations, and dry-run alerts without duplicates", (t) => {
  const f = fixture(t, { gapSeconds: 120, alerts: { enabled: true, dryRun: true } });
  const monitor = new GapMonitor({ config: f.config, stateFile: f.file, record: f.record, now: f.now });
  monitor.update(true, "none");
  f.advance(1000);
  monitor.update(false, "debug-port-unreachable");
  f.advance(119999);
  monitor.tick();
  assert.equal(readState(f.file).state, "degraded");
  f.advance(1);
  monitor.tick();
  monitor.tick();
  assert.equal(readState(f.file).state, "down");
  assert.equal(f.records.filter((record) => record.health === "gap-down").length, 1);
  assert.equal(f.records.filter((record) => record.health === "alert-dry-run").length, 1);
  monitor.update(false, "page-missing");
  f.advance(2000);
  monitor.update(true, "none");
  const recovered = f.records.filter((record) => record.health === "gap-recovered").at(-1);
  assert.equal(recovered.gap_duration_ms, 122000);
  assert.deepEqual(f.records.filter((record) => record.health === "alert-dry-run").map((record) => record.transition), ["down", "recovered"]);
  const status = statusFromState(readState(f.file), true, f.now(), 120);
  assert.equal(status.connection, "healthy");
  assert.equal(status.last_gap_duration_ms, 122000);
  assert.equal(status.signed_in, "unknown");
});

test("restart preserves approximate gap and status reports stopped and stale watchers", (t) => {
  const f = fixture(t, { gapSeconds: 10 });
  const first = new GapMonitor({ config: f.config, stateFile: f.file, record: f.record, now: f.now });
  first.update(true, "none");
  f.advance(30000);
  assert.equal(statusFromState(readState(f.file), true, f.now(), 10).connection, "down");
  assert.equal(statusFromState(readState(f.file), false, f.now(), 10).reason, "watcher-stopped");
  const second = new GapMonitor({ config: f.config, stateFile: f.file, record: f.record, now: f.now });
  assert.equal(readState(f.file).state, "down");
  assert.equal(f.records.some((record) => record.health === "watcher-restarted"), true);
  second.update(true, "none");
  assert.equal(readState(f.file).last_gap_duration_ms, 30000);
});

test("a missed heartbeat is reported as an approximate gap after resume", (t) => {
  const f = fixture(t, { gapSeconds: 10, alerts: { enabled: true, dryRun: true } });
  const monitor = new GapMonitor({ config: f.config, stateFile: f.file, record: f.record, now: f.now });
  monitor.update(true, "none");
  f.advance(30000);
  monitor.update(true, "none");
  const down = f.records.find((record) => record.health === "gap-down");
  assert.equal(down.reason, "watcher-unresponsive");
  assert.equal(down.gap_duration_ms, 30000);
  assert.equal(f.records.filter((record) => record.health === "gap-recovered").at(-1).gap_duration_ms, 30000);
  assert.deepEqual(f.records.filter((record) => record.health === "alert-dry-run").map((record) => record.transition), ["down", "recovered"]);
});

test("alert uses fixed generic argv and limited environment, closes stdin, and enforces overlap and cooldown", async (t) => {
  const f = fixture(t, { gapSeconds: 1, alerts: { enabled: true, dryRun: false, cooldownSeconds: 300, timeoutSeconds: 4 } });
  const calls = [];
  const callbacks = [];
  const monitor = new GapMonitor({ config: f.config, stateFile: f.file, record: f.record, now: f.now,
    execute: (file, args, options, done) => {
      const stdin = new PassThrough();
      calls.push({ file, args, options, stdin });
      callbacks.push(done);
      return { stdin };
    } });
  monitor.update(true, "none");
  monitor.update(false, "debug-port-unreachable");
  f.advance(1000);
  monitor.tick();
  assert.equal(calls.length, 1);
  assert.equal(calls[0].file, "/usr/bin/osascript");
  assert.deepEqual(calls[0].args, ["-e", 'display notification "Snapchat monitor unavailable." with title "Snapchat monitor"']);
  assert.deepEqual(Object.keys(calls[0].options.env).sort(), ["HOME", "PATH", "TMPDIR"]);
  assert.equal(calls[0].options.timeout, 4000);
  assert.equal(calls[0].stdin.writableEnded, true);
  monitor.update(true, "none");
  assert.ok(f.records.some((record) => record.health === "alert-queued" && record.transition === "recovered"));
  callbacks[0](null);
  assert.equal(calls.length, 2);
  assert.match(calls[1].args[1], /connection recovered/);
  callbacks[1](null);
  await monitor.drain();
  monitor.update(false, "page-missing");
  f.advance(1000);
  monitor.tick();
  assert.equal(calls.length, 2);
  assert.ok(f.records.some((record) => record.health === "alert-skipped-cooldown" && record.transition === "down"));
  assert.ok(f.records.some((record) => record.health === "alert-success" && record.exit_code === 0));
});

test("only an attached, hooked Snapchat Web page is healthy", async () => {
  const states = [];
  let now = 0;
  const watcher = new CdpWatcher({ config: {}, options: {}, record() {},
    onState: (healthy, reason) => states.push({ healthy, reason }), now: () => now });
  const info = { targetId: "page", type: "page", url: "https://www.snapchat.com/web" };
  assert.equal(appPage({ ...info, url: "https://www.snapchat.com/accounts/login" }), false);
  watcher.connected = true;
  watcher.request = async (method, params = {}) => {
    if (method === "Target.getTargetInfo") return { targetInfo: info };
    if (method === "Target.attachToTarget") return { sessionId: "session" };
    if (method === "Runtime.evaluate") return { result: { value: params.expression.startsWith("document.readyState") ? true : ["page-show-notification"] } };
    return {};
  };
  await watcher.consider(info);
  now = 1500;
  await watcher.consider(info);
  assert.ok(states.some((state) => state.reason === "page-unattached"));
  assert.deepEqual(states.at(-1), { healthy: true, reason: "none" });
  watcher.handleMessage({ data: JSON.stringify({ method: "Runtime.executionContextsCleared", sessionId: "session" }) });
  assert.equal(states.at(-1).reason, "page-unattached");
  await watcher.consider(info);
  now = 3000;
  await watcher.consider(info);
  assert.equal(states.at(-1).healthy, true);
  watcher.handleMessage({ data: JSON.stringify({ method: "Target.targetDestroyed", params: { targetId: "page" } }) });
  assert.equal(states.at(-1).reason, "page-missing");
});

test("gap and alert records persist in SQLite without arbitrary data", (t) => {
  try { require("node:sqlite"); } catch { t.skip("node:sqlite unavailable"); return; }
  const f = fixture(t);
  const history = new History(path.join(f.dir, "history.sqlite"), 30);
  t.after(() => history.close());
  const row = { record_type: "health", observed_at: new Date().toISOString(), health: "gap-recovered",
    state: "healthy", reason: "none", gap_duration_ms: 1234, secret: "not stored" };
  history.insert(row);
  const record = history.list().find((item) => item.health === "gap-recovered");
  assert.equal(record.gap_duration_ms, 1234);
  assert.equal(JSON.stringify(record).includes("not stored"), false);
  assert.equal(history.db.prepare("PRAGMA user_version").get().user_version, 2);
});

test("existing version-one history migrates without losing records", (t) => {
  let DatabaseSync;
  try { ({ DatabaseSync } = require("node:sqlite")); } catch { t.skip("node:sqlite unavailable"); return; }
  const f = fixture(t);
  const file = path.join(f.dir, "history.sqlite");
  const old = new DatabaseSync(file);
  old.exec(`CREATE TABLE events (nonce TEXT PRIMARY KEY, observed_at TEXT, event_type TEXT, is_target INTEGER,
    identity_basis TEXT, confidence TEXT, hook TEXT, contact_uuid TEXT);
    CREATE TABLE health (id TEXT PRIMARY KEY, observed_at TEXT, health TEXT, target_type TEXT);
    CREATE TABLE triggers (attempt_id TEXT, status TEXT, observed_at TEXT, event_type TEXT, nonce TEXT,
      trigger_kind TEXT, exit_code INTEGER, duration_ms INTEGER, PRIMARY KEY (attempt_id, status));
    PRAGMA user_version=1;`);
  old.prepare("INSERT INTO health VALUES (?, ?, ?, ?)").run("old", new Date().toISOString(), "cdp-connected", null);
  old.close();
  const history = new History(file, 30);
  t.after(() => history.close());
  assert.equal(history.db.prepare("PRAGMA user_version").get().user_version, 2);
  assert.equal(history.list().find((record) => record.id === "old").health, "cdp-connected");
});

test("mock CDP connection records gap recovery and shutdown through the real pipeline", async (t) => {
  try { require("node:sqlite"); } catch { t.skip("node:sqlite unavailable"); return; }
  const f = fixture(t);
  const config = validateConfig({ targetUuid: uuid });
  const db = path.join(f.dir, "history.sqlite");
  const pipeline = new Pipeline({ config, log: path.join(f.dir, "events.jsonl"), rawLog: path.join(f.dir, "raw.jsonl"),
    database: db, stateFile: path.join(f.dir, "trigger-state.json") });
  const monitor = new GapMonitor({ config: config.monitor, stateFile: f.file,
    record: (record) => pipeline.record(record) });
  const info = { targetId: "page", type: "page", url: "https://www.snapchat.com/web" };
  class Socket {
    constructor() { this.listeners = {}; this.readyState = 0; setImmediate(() => { this.readyState = 1; this.emit("open", {}); }); }
    addEventListener(name, callback) { (this.listeners[name] ||= []).push(callback); }
    emit(name, event) { for (const callback of this.listeners[name] || []) callback(event); }
    send(encoded) {
      const { id, method, params } = JSON.parse(encoded);
      let result = {};
      if (method === "Target.getTargets") result = { targetInfos: [info] };
      if (method === "Target.getTargetInfo") result = { targetInfo: info };
      if (method === "Target.attachToTarget") result = { sessionId: "session" };
      if (method === "Runtime.evaluate") result = { result: { value:
        params.expression.startsWith("document.readyState") ? true : ["page-show-notification"] } };
      setImmediate(() => this.emit("message", { data: JSON.stringify({ id, result }) }));
    }
    close() { if (this.readyState !== 3) { this.readyState = 3; this.emit("close", {}); } }
  }
  let watcher;
  let now = 0;
  watcher = new CdpWatcher({ config, options: {}, WebSocketImpl: Socket, scanInterval: 10, now: () => { now += 1500; return now; },
    fetchImpl: async () => ({ ok: true, json: async () => ({ webSocketDebuggerUrl: "ws://127.0.0.1:9222/devtools/browser/mock" }) }),
    onState: (healthy, reason) => monitor.update(healthy, reason),
    record: (record) => {
      pipeline.record(record);
      if (record.health === "hook-installed") setImmediate(() => watcher.stop());
    } });
  await watcher.connect();
  monitor.stop();
  await monitor.drain();
  await pipeline.close();
  const history = new History(db, 30);
  t.after(() => history.close());
  const health = history.list().filter((record) => record.record_type === "health").map((record) => record.health);
  for (const expected of ["watcher-started", "gap-started", "gap-recovered", "disconnected", "watcher-stopped"]) {
    assert.ok(health.includes(expected), `missing ${expected}`);
  }
});
