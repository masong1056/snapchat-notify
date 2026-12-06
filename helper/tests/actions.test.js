"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const crypto = require("node:crypto");
const { PassThrough } = require("node:stream");
const { validateConfig, effectiveActions } = require("../config");
const { Triggers } = require("../triggers");

const first = "55555555-5555-4555-8555-555555555555";
const second = "66666666-6666-4666-8666-666666666666";
const event = (fields = {}) => ({
  record_type: "event", observed_at: new Date().toISOString(), event_type: "chat",
  is_target: true, identity_basis: "uuid-candidate", confidence: "hook-observed",
  source: "cdp-notification", hook: "page-show-notification", nonce: crypto.randomUUID(), ...fields
});
const folder = (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "snap-actions-test-"));
  fs.chmodSync(dir, 0o700);
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  return dir;
};
const script = (dir, name, mode = 0o700) => {
  const file = path.join(dir, name);
  fs.writeFileSync(file, "#!/bin/sh\n");
  fs.chmodSync(file, mode);
  return file;
};
const people = [{ uuid: first, confirmed: true }, { uuid: second, confirmed: true }];
const config = (actions, trigger = {}) => validateConfig({ targets: people,
  trigger: { enabled: true, dryRun: false, cooldownSeconds: 0, actions, ...trigger } });
const shortcut = (id, extra = {}) => ({ id, label: id, kind: "shortcut", shortcut: `Run ${id}`, ...extra });

function harness(t, cfg) {
  const calls = [];
  const records = [];
  const watcher = new Triggers(cfg, path.join(folder(t), "state.json"), (record) => records.push(record),
    (file, args, options, done) => {
      const stdin = new PassThrough();
      let input = "";
      stdin.on("data", (chunk) => { input += chunk; });
      calls.push({ file, args, options, input: () => input });
      setImmediate(() => done(null));
      return { stdin };
    });
  return { calls, records, watcher };
}

test("older single Shortcut and script settings become two actions for everyone", () => {
  const cfg = validateConfig({ targetUuid: first, confirmedTargetUuid: first,
    trigger: { enabled: true, shortcut: "Example", script: "/tmp/example.sh", shortcutInputFields: ["sender"] } });
  assert.equal(cfg.trigger.actions, undefined);
  assert.deepEqual(effectiveActions(cfg.trigger).map((a) => [a.id, a.kind, a.person, a.legacy, a.inputFields]),
    [["shortcut", "shortcut", "", true, ["sender"]], ["script", "script", "", true, []]]);
});

test("actions are validated strictly", () => {
  const script0 = "/tmp/example.sh";
  const bad = (actions, trigger) => assert.throws(() => config(actions, trigger), /Invalid trigger\.actions\./);
  assert.equal(config([shortcut("a"), { id: "b", label: "b", kind: "script", script: script0, person: second }]).trigger.actions.length, 2);
  bad([shortcut("a"), shortcut("a")]);
  bad([shortcut("a", { person: "77777777-7777-4777-8777-777777777777" })]);
  bad([{ id: "a", label: "a", kind: "script", script: "relative.sh" }]);
  bad([{ id: "a", label: "a", kind: "script", script: script0, shortcut: "Mixed" }]);
  bad([{ id: "a", label: "a", kind: "script", script: script0, inputFields: ["activity"] }]);
  bad([shortcut("a", { eventTypes: [] })]);
  bad([shortcut("a", { timeoutSeconds: 0 })]);
  bad([shortcut("a", { extra: true })]);
  bad(Array.from({ length: 11 }, (_, i) => shortcut(`a${i}`)));
  bad([shortcut("a")], { shortcut: "Also the old field" });
  assert.throws(() => config([shortcut("a", { enabled: false })]), /Enabling triggers requires/);
});

test("each action runs only for its person and activity types", async (t) => {
  const dir = folder(t);
  const mine = script(dir, "mine.sh");
  const { calls, watcher } = harness(t, config([
    shortcut("everyone"),
    shortcut("only-first", { person: first, eventTypes: ["snap"] }),
    { id: "second-script", label: "Second", kind: "script", script: mine, person: second }
  ], { eventTypes: ["chat", "snap"] }));
  for (const [type, index] of [["chat", 0], ["snap", 0], ["chat", 1], ["calling", 1]]) {
    watcher.handle(event({ event_type: type }), "A", watcher.config.targets[index]);
    await watcher.drain();
  }
  assert.deepEqual(calls.map((call) => call.args.at(-1) ?? call.file),
    ["Run everyone", "Run everyone", "Run only-first", "Run everyone", mine]);
});

test("two actions for one person both run, with their own time limits", async (t) => {
  const { calls, watcher } = harness(t, config([shortcut("a", { timeoutSeconds: 5 }), shortcut("b")], { timeoutSeconds: 40 }));
  watcher.handle(event(), "A", watcher.config.targets[0]);
  await watcher.drain();
  assert.deepEqual(calls.map((call) => [call.args.at(-1), call.options.timeout]), [["Run a", 5000], ["Run b", 40000]]);
});

test("a script gets only fixed environment variables, and the sender only when chosen", async (t) => {
  const dir = folder(t);
  const plain = script(dir, "plain.sh");
  const named = script(dir, "named.sh");
  const { calls, watcher } = harness(t, config([
    { id: "plain", label: "plain", kind: "script", script: plain },
    { id: "named", label: "named", kind: "script", script: named, inputFields: ["sender"] }
  ]));
  watcher.handle(event(), "Avery\u202e\nX", watcher.config.targets[0]);
  await watcher.drain();
  assert.equal("SNAP_SENDER" in calls[0].options.env, false);
  assert.equal(calls[1].options.env.SNAP_SENDER, "AveryX");
  assert.deepEqual(calls[0].args, []);
  assert.deepEqual(Object.keys(calls[0].options.env).sort(),
    ["HOME", "PATH", "SNAP_EVENT_TYPE", "SNAP_IS_TARGET", "SNAP_NONCE", "SNAP_OBSERVED_AT", "TMPDIR"]);
});

test("a missing or changeable script is refused and recorded as a failure", async (t) => {
  const dir = folder(t);
  const open = script(dir, "open.sh", 0o770 | 0o002);
  const noExec = script(dir, "noexec.sh", 0o600);
  const safe = script(dir, "safe.sh");
  const { calls, records, watcher } = harness(t, config([
    { id: "open", label: "open", kind: "script", script: open },
    { id: "noexec", label: "noexec", kind: "script", script: noExec },
    { id: "gone", label: "gone", kind: "script", script: path.join(dir, "gone.sh") },
    { id: "safe", label: "safe", kind: "script", script: safe }
  ]));
  const original = console.error;
  console.error = () => {};
  try { watcher.handle(event(), "A", watcher.config.targets[0]); } finally { console.error = original; }
  await watcher.drain();
  assert.deepEqual(calls.map((call) => call.file), [safe]);
  assert.deepEqual(records.map((record) => record.status).sort(), ["failure", "failure", "failure", "started", "success"]);
  assert.equal(JSON.stringify(records).includes(dir), false);
});

test("test mode records every action without running any", async (t) => {
  const { calls, records, watcher } = harness(t, config([shortcut("a"), shortcut("b")], { dryRun: true }));
  watcher.handle(event(), "A", watcher.config.targets[0]);
  await watcher.drain();
  assert.equal(calls.length, 0);
  assert.deepEqual(records.map((record) => record.status), ["dry_run", "dry_run"]);
});
