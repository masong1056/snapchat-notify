"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const crypto = require("node:crypto");
const { execFileSync } = require("node:child_process");
const { PassThrough } = require("node:stream");
const { validateConfig, historyAccepts } = require("../config");
const { History, sanitized, importJsonl, toCsv } = require("../history");
const { Triggers } = require("../triggers");
const { Pipeline } = require("../pipeline");

const uuid = "55555555-5555-4555-8555-555555555555";
const baseConfig = () => validateConfig({ targetUuid: uuid });
const event = (fields = {}) => ({
  record_type: "event", observed_at: new Date().toISOString(), event_type: "chat",
  is_target: true, identity_basis: "uuid-candidate", confidence: "hook-observed",
  source: "cdp-notification", hook: "page-show-notification", nonce: crypto.randomUUID(), ...fields
});
const temporary = (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "snap-history-test-"));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  return dir;
};
let sqlite = true;
try { require("node:sqlite"); } catch { sqlite = false; }

test("configuration is backward-compatible, quiet by default and rejects unsafe values", () => {
  const config = baseConfig();
  assert.equal(config.history.targetOnly, true);
  assert.equal(config.history.jsonlAll, true);
  assert.equal(config.trigger.enabled, false);
  assert.equal(config.trigger.dryRun, true);
  assert.deepEqual(config.trigger.shortcutInputFields, []);
  assert.equal(config.trigger.eventTypes.includes("typing"), false);
  assert.equal(historyAccepts(event({ is_target: false }), config.history), false);
  assert.equal(historyAccepts(event({ is_target: true }), config.history), true);
  for (const input of [
    { targetUuid: uuid, trigger: { enabled: "true" } },
    { targetUuid: uuid, history: null },
    { targetUuid: uuid, trigger: { eventTypes: ["other"] } },
    { targetUuid: uuid, trigger: { script: "relative.sh" } },
    { targetUuid: uuid, trigger: { enabled: true, script: "/tmp/example.sh" } },
    { targetUuid: uuid, confirmedTargetUuid: uuid, trigger: { enabled: true } },
    { targetUuid: uuid, confirmedTargetUuid: "66666666-6666-4666-8666-666666666666", trigger: { enabled: true, script: "/tmp/example.sh" } },
    { targetUuid: uuid, history: { retentionDays: 0 } },
    { targetUuid: uuid, monitor: { alerts: { enabled: "yes" } } },
    { targetUuid: uuid, monitor: { gapSeconds: 0 } },
    { targetUuid: uuid, monitor: { alerts: { unknown: true } } },
    { targetUuid: uuid, typo: true }
  ]) assert.throws(() => validateConfig(input));
  assert.throws(() => validateConfig({ targets: Array.from({ length: 11 }, (_, i) =>
    ({ uuid: `11111111-1111-4111-8111-${String(i).padStart(12, "0")}` })) }));
});

test("multiple targets have independent persisted cooldowns without storing their identities", async (t) => {
  const dir = temporary(t);
  const other = "66666666-6666-4666-8666-666666666666";
  const config = validateConfig({ targets: [
    { uuid, displayName: "Avery", confirmed: true, enabled: true },
    { uuid: other, displayName: "Blair", confirmed: true, enabled: true }
  ], trigger: { enabled: true, dryRun: true, shortcut: "Example", cooldownSeconds: 60 } });
  const records = [];
  const file = path.join(dir, "state.json");
  const watcher = new Triggers(config, file, (item) => records.push(item));
  const first = event();
  watcher.handle(first, "Avery", config.targets[0]);
  watcher.handle(event(), "Blair", config.targets[1]);
  watcher.handle(event(), "Avery", config.targets[0]);
  assert.deepEqual(records.map((item) => item.status), ["dry_run", "dry_run", "skipped_cooldown"]);
  const restarted = new Triggers(config, file, (item) => records.push(item));
  restarted.handle(event(), "Blair", config.targets[1]);
  restarted.handle(first, "Avery", config.targets[0]);
  assert.deepEqual(records.slice(-2).map((item) => item.status), ["skipped_cooldown", "skipped_duplicate"]);
  const state = fs.readFileSync(file, "utf8");
  for (const secret of [uuid, other, "Avery", "Blair"]) assert.equal(state.includes(secret), false);
  assert.equal(JSON.stringify(records).includes("Avery"), false);
  await watcher.drain();
});

test("migrating a legacy cooldown conservatively suppresses each target", (t) => {
  const dir = temporary(t);
  const file = path.join(dir, "state.json");
  fs.writeFileSync(file, JSON.stringify({ nonces: [], lastByType: { chat: Date.now() } }));
  const config = validateConfig({ targets: [
    { uuid, confirmed: true }, { uuid: "66666666-6666-4666-8666-666666666666", confirmed: true }
  ], trigger: { enabled: true, shortcut: "Example", cooldownSeconds: 60 } });
  const statuses = [];
  const watcher = new Triggers(config, file, (item) => statuses.push(item.status));
  for (const target of config.targets) watcher.handle(event(), undefined, target);
  assert.deepEqual(statuses, ["skipped_cooldown", "skipped_cooldown"]);
});

test("unconfirmed or detached targets cannot run actions", (t) => {
  const config = validateConfig({ targets: [{ uuid, confirmed: false }],
    trigger: { enabled: true, shortcut: "Example" } });
  const records = [];
  const watcher = new Triggers(config, path.join(temporary(t), "state.json"), (item) => records.push(item));
  watcher.handle(event(), "Avery", config.targets[0]);
  watcher.handle(event(), "Avery", { ...config.targets[0], confirmed: true });
  assert.deepEqual(records, []);
});

test("multiple targets send their own Shortcut inputs while scripts receive none", async (t) => {
  const config = validateConfig({ targets: [
    { uuid, confirmed: true }, { uuid: "66666666-6666-4666-8666-666666666666", confirmed: true }
  ], trigger: { enabled: true, dryRun: false, shortcut: "Example", script: "/tmp/example.sh",
    shortcutInputFields: ["sender", "activity"], cooldownSeconds: 30 } });
  const calls = [], callbacks = [], records = [];
  const watcher = new Triggers(config, path.join(temporary(t), "state.json"), (record) => records.push(record),
    (file, args, options, done) => {
      const stdin = new PassThrough();
      let input = "";
      stdin.on("data", (chunk) => { input += chunk; });
      calls.push({ file, input: () => input });
      callbacks.push(done);
      return { stdin };
    });
  watcher.handle(event({ event_type: "chat" }), "Avery", config.targets[0]);
  watcher.handle(event({ event_type: "snap" }), "Blair", config.targets[1]);
  assert.deepEqual(calls.map((call) => call.input() && JSON.parse(call.input())),
    [{ sender: "Avery", activity: "Chat" }, "", { sender: "Blair", activity: "Snap" }, ""]);
  callbacks.forEach((done) => done(null));
  await watcher.drain();
  assert.equal(JSON.stringify(records).includes("Avery"), false);
  assert.equal(JSON.stringify(records).includes("Blair"), false);
});

test("selected Shortcut details are sent only on stdin and never stored with records", async (t) => {
  const dir = temporary(t);
  const config = validateConfig({ targetUuid: uuid, confirmedTargetUuid: uuid, trigger: {
    enabled: true, dryRun: false, shortcut: "Example", script: "/tmp/example.sh", cooldownSeconds: 0,
    shortcutInputFields: ["sender", "activity", "time"]
  } });
  const calls = [];
  const callbacks = [];
  class MemoryHistory { insert(record) { assert.equal(JSON.stringify(record).includes("Avery"), false); } close() {} }
  const log = path.join(dir, "events.jsonl");
  const pipeline = new Pipeline({ config, log, rawLog: path.join(dir, "raw.jsonl"),
    database: path.join(dir, "history.sqlite"), stateFile: path.join(dir, "state.json"), HistoryImpl: MemoryHistory,
    execute: (file, args, options, done) => {
      const stdin = new PassThrough();
      let input = "";
      stdin.on("data", (chunk) => { input += chunk; });
      calls.push({ file, args, options, input: () => input });
      callbacks.push(done);
      return { stdin };
    } });
  const source = event({ event_type: "snap", observed_at: "2026-01-01T12:00:00.000Z" });
  pipeline.record(source, false, "Avery\u202e\"; echo unsafe");
  assert.deepEqual(JSON.parse(calls[0].input()), {
    sender: "Avery\"; echo unsafe", activity: "Snap", time: source.observed_at
  });
  assert.equal(calls[1].input(), "");
  assert.deepEqual(calls[0].args, ["run", "--", "Example"]);
  assert.equal(JSON.stringify(calls[0].options.env).includes("Avery"), false);
  callbacks.forEach((done) => done(null));
  await pipeline.close();
  for (const file of [log, path.join(dir, "state.json")]) {
    assert.equal(fs.readFileSync(file, "utf8").includes("Avery"), false);
  }
});

test("Shortcut inputs are opt-in, omit unavailable names and never run in dry run", async (t) => {
  const dir = temporary(t);
  const calls = [];
  const callbacks = [];
  const execute = (file, args, options, done) => {
    const stdin = new PassThrough();
    let input = "";
    stdin.on("data", (chunk) => { input += chunk; });
    calls.push(() => input);
    callbacks.push(done);
    return { stdin };
  };
  const make = (trigger) => validateConfig({ targetUuid: uuid, confirmedTargetUuid: uuid,
    trigger: { enabled: true, shortcut: "Example", cooldownSeconds: 0, ...trigger } });
  const off = new Triggers(make({ dryRun: false }), path.join(dir, "off.json"), () => {}, execute);
  off.handle(event(), "Avery");
  assert.equal(calls[0](), "");
  callbacks.shift()(null);
  await off.drain();
  const selected = new Triggers(make({ dryRun: false, shortcutInputFields: ["sender", "activity"] }),
    path.join(dir, "selected.json"), () => {}, execute);
  selected.handle(event({ is_target: false }), "Avery");
  selected.handle(event({ identity_basis: "display-name" }), "Avery");
  assert.equal(calls.length, 1);
  selected.handle(event(), "\u202e\u0000");
  assert.deepEqual(JSON.parse(calls[1]()), { activity: "Chat" });
  callbacks.shift()(null);
  await selected.drain();
  const dry = new Triggers(make({ dryRun: true, shortcutInputFields: ["sender"] }),
    path.join(dir, "dry.json"), () => {}, execute);
  dry.handle(event(), "Avery");
  assert.equal(calls.length, 2);
});

test("failed Shortcut stdin reports failure without exposing the input", async (t) => {
  const dir = temporary(t);
  const records = [];
  let done;
  const stdin = new PassThrough();
  const config = validateConfig({ targetUuid: uuid, confirmedTargetUuid: uuid, trigger: {
    enabled: true, dryRun: false, shortcut: "Example", shortcutInputFields: ["sender"]
  } });
  const triggers = new Triggers(config, path.join(dir, "state.json"), (record) => records.push(record),
    (file, args, options, callback) => { done = callback; return { stdin }; });
  triggers.handle(event(), "Avery");
  stdin.emit("error", Object.assign(new Error("Avery"), { code: "EPIPE" }));
  done(null);
  await triggers.drain();
  assert.equal(records.at(-1).status, "failure");
  assert.equal(JSON.stringify(records).includes("Avery"), false);
});

test("history stores only allowlisted fields, imports idempotently and respects retention", { skip: !sqlite }, async (t) => {
  const dir = temporary(t);
  const history = new History(path.join(dir, "history.sqlite"), 30);
  t.after(() => history.close());
  const source = event({ title: "secret sender", body: "secret message", shape: { arbitrary: "secret" } });
  const old = event({ observed_at: new Date(Date.now() - 31 * 86400000).toISOString() });
  const other = event({ is_target: false });
  const health = { record_type: "health", observed_at: source.observed_at, health: "cdp-connected", title: "secret" };
  const input = path.join(dir, "events.jsonl");
  fs.writeFileSync(input, [source, old, other, health].map(JSON.stringify).join("\n") + "\n");
  assert.deepEqual(await importJsonl(history, input, baseConfig()), { inserted: 2, skipped: 2 });
  assert.deepEqual(await importJsonl(history, input, baseConfig()), { inserted: 0, skipped: 4 });
  const records = history.list(-1);
  assert.equal(records.length, 2);
  assert.equal(records.find((item) => item.record_type === "event").contact_uuid, null);
  assert.equal(JSON.stringify(records).includes("secret"), false);
  assert.equal(toCsv(records).includes("secret"), false);
  assert.equal(sanitized({ ...source, hook: "secret" }), null);
  assert.equal(history.insert(event(), uuid), true);
  assert.equal(history.list(-1).find((item) => item.contact_uuid === uuid).is_target, true);
  history.prune(Date.now() + 31 * 86400000);
  assert.equal(history.list(-1).length, 0);
});

test("SQLite errors preserve JSONL, and filtered records remain available for debugging", async (t) => {
  const dir = temporary(t);
  const config = baseConfig();
  class UnavailableHistory { constructor() { throw new Error("locked"); } }
  const log = path.join(dir, "events.jsonl");
  const pipeline = new Pipeline({ config, log, rawLog: path.join(dir, "raw.jsonl"),
    database: path.join(dir, "history.sqlite"), stateFile: path.join(dir, "state.json"), HistoryImpl: UnavailableHistory });
  const target = event();
  const other = event({ is_target: false });
  pipeline.record(target);
  pipeline.record(other);
  await pipeline.close();
  const records = fs.readFileSync(log, "utf8").trim().split("\n").map(JSON.parse);
  assert.equal(records[0].health, "history-error");
  assert.deepEqual(records.slice(1).map((item) => item.nonce), [target.nonce, other.nonce]);
  assert.equal(JSON.stringify(records).includes("locked"), false);
});

test("triggers require explicit enablement, confirmed UUID matching and type allowlists", (t) => {
  const dir = temporary(t);
  const output = [];
  const enabled = validateConfig({ targetUuid: uuid, confirmedTargetUuid: uuid,
    history: { eventTypes: ["chat", "typing"] },
    trigger: { enabled: true, script: "/tmp/example.sh", cooldownSeconds: 0 } });
  const triggers = new Triggers(enabled, path.join(dir, "state.json"), (record) => output.push(record),
    () => assert.fail("dry-run must not execute"));
  triggers.handle(event({ identity_basis: "display-name" }));
  triggers.handle(event({ is_target: false }));
  triggers.handle(event({ event_type: "typing" }));
  triggers.handle(event({ event_type: "snap" }));
  assert.equal(output.length, 0);
  triggers.handle(event());
  assert.equal(output[0].status, "dry_run");
  assert.equal(fs.statSync(path.join(dir, "state.json")).mode & 0o077, 0);
});

test("event type selection applies to both configured actions", (t) => {
  const dir = temporary(t);
  const output = [];
  const config = validateConfig({ targetUuid: uuid, confirmedTargetUuid: uuid,
    history: { eventTypes: ["chat", "snap"] },
    trigger: { enabled: true, script: "/tmp/example.sh", shortcut: "Example", eventTypes: ["snap"], cooldownSeconds: 0 } });
  const triggers = new Triggers(config, path.join(dir, "state.json"), (record) => output.push(record));
  triggers.handle(event({ event_type: "chat" }));
  triggers.handle(event({ event_type: "typing" }));
  triggers.handle(event({ event_type: "snap" }));
  assert.deepEqual(output.map((record) => [record.event_type, record.trigger_kind, record.status]), [
    ["snap", "shortcut", "dry_run"], ["snap", "script", "dry_run"]
  ]);
});

test("trigger cooldown and nonce dedup survive restart; typing can be explicitly enabled", (t) => {
  const dir = temporary(t);
  const state = path.join(dir, "state.json");
  const config = validateConfig({ targetUuid: uuid, confirmedTargetUuid: uuid,
    trigger: { enabled: true, script: "/tmp/example.sh", eventTypes: ["chat", "typing"], cooldownSeconds: 30 } });
  const output = [];
  const record = (item) => output.push(item);
  const first = event();
  new Triggers(config, state, record).handle(first);
  const restarted = new Triggers(config, state, record);
  restarted.handle(first);
  restarted.handle(event());
  restarted.handle(event({ event_type: "typing" }));
  assert.deepEqual(output.map((item) => item.status), ["dry_run", "skipped_duplicate", "skipped_cooldown", "dry_run"]);
});

test("real triggers use argv and restricted environment, refuse overlap and record outcomes", async (t) => {
  const dir = temporary(t);
  const output = [];
  const callbacks = [];
  const config = validateConfig({ targetUuid: uuid, confirmedTargetUuid: uuid, trigger: {
    enabled: true, dryRun: false, script: "/tmp/action.sh", shortcut: "Name; not shell",
    cooldownSeconds: 0, timeoutSeconds: 3
  } });
  const calls = [];
  const execute = (file, args, options, callback) => {
    const stdin = new PassThrough();
    calls.push({ file, args, options, stdin });
    callbacks.push(callback);
    return { stdin };
  };
  const triggers = new Triggers(config, path.join(dir, "state.json"), (record) => output.push(record), execute);
  const first = event();
  triggers.handle(first);
  triggers.handle(event());
  assert.deepEqual(calls.map((call) => [call.file, call.args]), [
    ["/usr/bin/shortcuts", ["run", "--", "Name; not shell"]], ["/tmp/action.sh", []]
  ]);
  assert.deepEqual(Object.keys(calls[0].options.env).sort(), [
    "HOME", "PATH", "SNAP_EVENT_TYPE", "SNAP_IS_TARGET", "SNAP_NONCE", "SNAP_OBSERVED_AT", "TMPDIR"
  ].sort());
  assert.equal(calls[0].options.timeout, 3000);
  assert.equal(calls[0].options.killSignal, "SIGKILL");
  assert.ok(calls.every((call) => call.stdin.writableEnded));
  assert.deepEqual(output.map((record) => record.status), ["started", "started", "skipped_overlap", "skipped_overlap"]);
  callbacks[0](null);
  callbacks[1]({ killed: true, signal: "SIGKILL" });
  await triggers.drain();
  assert.deepEqual(output.slice(-2).map((record) => record.status), ["success", "timeout"]);
  assert.equal(output.at(-2).exit_code, 0);
});

test("quiet JSONL excludes filtered events while retaining health", async (t) => {
  const dir = temporary(t);
  const config = validateConfig({ targetUuid: uuid, history: { jsonlAll: false, eventTypes: ["chat"] } });
  class MemoryHistory { insert() {} close() {} }
  const log = path.join(dir, "events.jsonl");
  const pipeline = new Pipeline({ config, log, rawLog: path.join(dir, "raw.jsonl"),
    database: path.join(dir, "history.sqlite"), stateFile: path.join(dir, "state.json"), HistoryImpl: MemoryHistory });
  pipeline.record(event({ is_target: false }));
  pipeline.record(event({ event_type: "typing" }));
  pipeline.record(event());
  pipeline.record({ record_type: "health", observed_at: new Date().toISOString(), health: "cdp-connected" });
  await pipeline.close();
  assert.deepEqual(fs.readFileSync(log, "utf8").trim().split("\n").map((line) => JSON.parse(line).record_type), ["event", "health"]);
});

test("pipeline writes event before action and persists failed trigger outcome", { skip: !sqlite }, async (t) => {
  const dir = temporary(t);
  const config = validateConfig({ targetUuid: uuid, confirmedTargetUuid: uuid,
    trigger: { enabled: true, dryRun: false, script: "/tmp/example.sh", cooldownSeconds: 0 } });

  const log = path.join(dir, "events.jsonl");
  let callback;
  const pipeline = new Pipeline({ config, log, rawLog: path.join(dir, "raw.jsonl"),
    database: path.join(dir, "history.sqlite"), stateFile: path.join(dir, "state.json"),
    execute: (file, args, options, done) => {
      const before = fs.readFileSync(log, "utf8").trim().split("\n").map(JSON.parse);
      assert.deepEqual(before.map((record) => record.record_type), ["event", "trigger"]);
      assert.equal(before[1].status, "started");
      callback = done;
      return { stdin: null };
    } });
  pipeline.record(event());
  callback({ code: 2 });
  await pipeline.close();
  const history = new History(path.join(dir, "history.sqlite"), 30);
  t.after(() => history.close());
  const failure = history.list().find((record) => record.status === "failure");
  assert.equal(failure.exit_code, 2);
  assert.equal(failure.trigger_kind, "script");
  assert.equal(typeof failure.duration_ms, "number");
});

test("target action starts before a failing contact label write", { skip: !sqlite }, async (t) => {
  const dir = temporary(t);
  const config = validateConfig({ targetUuid: uuid, confirmedTargetUuid: uuid,
    trigger: { enabled: true, dryRun: false, script: "/tmp/example.sh", cooldownSeconds: 0 } });
  const order = [];
  let callback;
  const pipeline = new Pipeline({ config, log: path.join(dir, "events.jsonl"), rawLog: path.join(dir, "raw.jsonl"),
    database: path.join(dir, "history.sqlite"), stateFile: path.join(dir, "state.json"),
    labelEvent: () => { order.push("label"); throw new Error("private contact data"); },
    execute: (file, args, options, done) => {
      order.push("action");
      callback = done;
      return { stdin: null };
    } });
  pipeline.record(event());
  assert.deepEqual(order, ["action", "label"]);
  callback(null);
  await pipeline.close();
});

test("trigger closes stdin so a real EOF-waiting process can finish", async (t) => {
  const dir = temporary(t);
  const output = [];
  const config = validateConfig({ targetUuid: uuid, confirmedTargetUuid: uuid,
    trigger: { enabled: true, dryRun: false, script: "/bin/cat", timeoutSeconds: 1 } });
  const triggers = new Triggers(config, path.join(dir, "state.json"), (record) => output.push(record));
  triggers.handle(event());
  await triggers.drain();
  assert.deepEqual(output.map((record) => record.status), ["started", "success"]);
  assert.equal(output[1].exit_code, 0);
});

test("history and status CLI commands use existing JSONL without overwriting exports", { skip: !sqlite }, (t) => {
  const dir = temporary(t);
  const helper = path.join(dir, "helper");
  fs.mkdirSync(path.join(helper, "data"), { recursive: true });
  for (const file of ["cli.js", "lib.js", "cdp.js", "hook.js", "config.js", "contacts.js", "history.js", "pipeline.js", "triggers.js", "agents.js", "lock.js", "monitor.js", "status-json.js", "layout.js", "browser-recovery.js", ...fs.readdirSync(path.join(__dirname, "..")).filter((name) => /^remote-.*\.js$/.test(name))]) {
    fs.copyFileSync(path.join(__dirname, "..", file), path.join(helper, file));
  }
  fs.writeFileSync(path.join(helper, "config.json"), JSON.stringify({ targetUuid: uuid }));
  const target = event();
  const other = event({ is_target: false, title: "private-name", body: "private-body" });
  fs.writeFileSync(path.join(helper, "data", "events.jsonl"), [
    { record_type: "health", observed_at: new Date().toISOString(), health: "cdp-connected" },
    target, other
  ].map(JSON.stringify).join("\n") + "\n");
  const cli = (...args) => execFileSync(process.execPath, [path.join(helper, "cli.js"), ...args], { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] });
  assert.match(cli("history", "import"), /Imported 2 records; skipped 1/);
  assert.equal(JSON.parse(cli("history", "list")).filter((record) => record.record_type === "event").length, 1);
  const status = JSON.parse(cli("status"));
  assert.equal(status.connection, "down");
  assert.equal(status.last_event.event_type, "chat");
  assert.equal(JSON.stringify(status).includes(other.nonce), false);
  const machine = cli("status", "--json");
  assert.equal(JSON.parse(machine).schema_version, 1);
  assert.equal(JSON.parse(machine).last_event.event_type, "chat");
  for (const secret of [uuid, target.nonce, other.nonce]) assert.equal(machine.includes(secret), false);
  const exportFile = path.join(dir, "out.csv");
  const local = new History(path.join(helper, "data", "history.sqlite"), 30);
  const extra = event();
  local.insert(extra, uuid);
  local.close();
  cli("history", "export", "csv", exportFile);
  assert.match(fs.readFileSync(exportFile, "utf8"), /record_type,observed_at/);
  const jsonFile = path.join(dir, "out.json");
  const logFile = path.join(dir, "out.jsonl");
  cli("history", "export", "json", jsonFile);
  cli("export", logFile);
  for (const output of [cli("status"), machine, cli("tail"), cli("history", "list"),
    fs.readFileSync(exportFile, "utf8"), fs.readFileSync(jsonFile, "utf8"), fs.readFileSync(logFile, "utf8")]) {
    for (const secret of [uuid, target.nonce, other.nonce, extra.nonce, "private-name", "private-body"]) {
      assert.equal(output.includes(secret), false);
    }
  }
  assert.throws(() => cli("history", "export", "csv", exportFile));
});

test("trigger state errors fail closed without starting an action", (t) => {
  const dir = temporary(t);
  const output = [];
  const config = validateConfig({ targetUuid: uuid, confirmedTargetUuid: uuid,
    trigger: { enabled: true, dryRun: false, script: "/tmp/action.sh" } });
  const triggers = new Triggers(config, path.join(dir, "state.json"), (record) => output.push(record),
    () => assert.fail("must not execute"));
  triggers.save = () => { throw new Error("disk full"); };
  triggers.handle(event());
  assert.equal(output[0].status, "state_error");
});

test("actual locked and corrupt databases leave event records in JSONL", { skip: !sqlite }, async (t) => {
  const dir = temporary(t);
  const config = baseConfig();
  const dbFile = path.join(dir, "history.sqlite");
  const first = new History(dbFile, 30);
  const pipeline = new Pipeline({ config, log: path.join(dir, "locked.jsonl"), rawLog: path.join(dir, "raw.jsonl"),
    database: dbFile, stateFile: path.join(dir, "state.json") });
  first.db.exec("BEGIN IMMEDIATE");
  const item = event();
  pipeline.record(item);
  first.db.exec("ROLLBACK");
  first.close();
  await pipeline.close();
  assert.match(fs.readFileSync(path.join(dir, "locked.jsonl"), "utf8"), new RegExp(item.nonce));
  const corruptFile = path.join(dir, "corrupt.sqlite");
  fs.writeFileSync(corruptFile, "not a database");
  const corrupt = new Pipeline({ config, log: path.join(dir, "corrupt.jsonl"), rawLog: path.join(dir, "raw.jsonl"),
    database: corruptFile, stateFile: path.join(dir, "state.json") });
  const next = event();
  corrupt.record(next);
  await corrupt.close();
  assert.match(fs.readFileSync(path.join(dir, "corrupt.jsonl"), "utf8"), new RegExp(next.nonce));
});
