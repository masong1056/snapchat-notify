"use strict";
const { test } = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { spawnSync } = require("node:child_process");
const { validateConfig } = require("../config");
const vectors = require("./config-vectors.json");

test("shared config vectors match backend validation", () => {
  for (const vector of vectors) {
    let valid = true;
    try { validateConfig(vector.config); } catch { valid = false; }
    assert.equal(valid, vector.valid, vector.name);
  }
});

test("config validate is side-effect-free and returns sanitized machine output", (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "snap-config-validate-"));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const file = path.join(dir, "config.json");
  fs.writeFileSync(file, JSON.stringify(vectors[0].config));
  const cli = path.join(__dirname, "../cli.js");
  const run = () => spawnSync(process.execPath, [cli, "config", "validate", file], { encoding: "utf8" });
  let result = run();
  assert.equal(result.status, 0);
  assert.deepEqual(JSON.parse(result.stdout), { valid: true });
  assert.deepEqual(fs.readdirSync(dir), ["config.json"]);
  fs.writeFileSync(file, '{"secret":"never output"}');
  result = run();
  assert.equal(result.status, 1);
  assert.deepEqual(JSON.parse(result.stdout), { valid: false, error: "Configuration is invalid or unreadable.", reason: "Invalid root configuration." });
  assert.doesNotMatch(result.stdout + result.stderr, /secret|never output/);
  assert.deepEqual(fs.readdirSync(dir), ["config.json"]);
  fs.writeFileSync(file, JSON.stringify({ ...vectors[0].config, monitor: { gapSeconds: -1 } }));
  result = run();
  assert.equal(JSON.parse(result.stdout).reason, "Invalid monitor.gapSeconds.");
  result = spawnSync(process.execPath, [cli, "config", "validate", path.join(dir, "secret-missing")], { encoding: "utf8" });
  assert.equal(JSON.parse(result.stdout).reason, "Configuration is invalid or unreadable.");
  assert.doesNotMatch(result.stdout + result.stderr, /secret-missing/);
});

test("CLI failures do not print local file paths", (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "snap-cli-error-"));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const home = path.join(dir, "private-home-name");
  fs.mkdirSync(home);
  const result = spawnSync(process.execPath, [path.join(__dirname, "../cli.js"), "status"],
    { encoding: "utf8", env: { ...process.env, SNAP_HOME: home } });
  assert.equal(result.status, 1);
  assert.match(result.stderr, /Operation failed \(ENOENT\)\./);
  assert.doesNotMatch(result.stdout + result.stderr, /private-home-name|config\.json/);
});
