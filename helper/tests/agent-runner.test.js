"use strict";

const { test } = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { spawnSync } = require("node:child_process");

test("agent runner creates private managed logs before starting its child", (t) => {
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "snap agent runner "));
  t.after(() => fs.rmSync(tmp, { recursive: true, force: true }));
  const prefix = path.join(tmp, "helper", "data", "agent-logs", "watcher");
  const home = path.join(tmp, "helper");
  const result = spawnSync(process.execPath, [
    path.join(__dirname, "../agent-runner.js"), prefix, "capture", process.execPath,
    "-e", "console.log(process.env.SNAP_HOME)"
  ], { env: { ...process.env, SNAP_HOME: home }, encoding: "utf8", timeout: 5000 });
  assert.equal(result.status, 0, result.stderr);
  const log = fs.readFileSync(`${prefix}.log`, "utf8");
  assert.match(log, /agent process starting/);
  assert.ok(log.includes(home));
  assert.match(log, /agent process exited \(0\)/);
  assert.equal(fs.statSync(path.dirname(prefix)).mode & 0o777, 0o700);
  assert.equal(fs.statSync(`${prefix}.log`).mode & 0o777, 0o600);
});
