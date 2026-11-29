"use strict";
const { test } = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { spawnSync } = require("node:child_process");
const { layout } = require("../layout");

test("legacy and managed layouts separate code and data and reject relative paths", (t) => {
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "snap-layout-"));
  t.after(() => fs.rmSync(tmp, { recursive: true, force: true }));
  const managed = path.join(tmp, "managed");
  fs.mkdirSync(path.join(managed, "data"), { recursive: true, mode: 0o700 });
  fs.writeFileSync(path.join(managed, "config.json"), JSON.stringify({ targetUuid: "11111111-1111-4111-8111-111111111111" }), { mode: 0o600 });
  const cli = path.join(__dirname, "../cli.js");
  const call = (home, ...args) => spawnSync(process.execPath, [cli, ...args], {
    encoding: "utf8", env: { ...process.env, SNAP_HOME: home }
  });
  const status = call(managed, "status", "--json");
  assert.equal(status.status, 0);
  assert.equal(JSON.parse(status.stdout).layout, "managed");
  assert.doesNotMatch(status.stdout, /11111111|snap-layout/);
  assert.equal(call("relative", "status", "--json").status, 1);
  fs.writeFileSync(path.join(managed, "data", "events.jsonl"), JSON.stringify({
    record_type: "health", observed_at: new Date().toISOString(), health: "watcher-started"
  }) + "\n", { mode: 0o600 });
  const imported = call(managed, "history", "import");
  assert.equal(imported.status, 0, imported.stderr);
  assert.match(imported.stdout, /Imported 1 records/);
  assert.equal(fs.statSync(path.join(managed, "data", "history.sqlite")).mode & 0o777, 0o600);
  assert.equal(JSON.parse(call(managed, "history", "list").stdout).length, 1);
  assert.equal(layout("/repo/helper").home, "/repo/helper");
  assert.equal(layout("/repo/helper", managed).data, path.join(managed, "data"));
  assert.throws(() => layout("/repo/helper", ""));
  assert.equal(fs.statSync(path.join(managed, "config.json")).mode & 0o777, 0o600);
});
