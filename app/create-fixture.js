"use strict";

// This creates a separate, explicitly simulated checkout for visual inspection.
const fs = require("node:fs");
const path = require("node:path");
const { DatabaseSync } = require("node:sqlite");

const root = process.argv[2];
const state = process.argv[3] || "healthy";
if (!root || !path.isAbsolute(root) || !["healthy", "degraded", "down"].includes(state)) {
  throw new Error("Usage: node app/create-fixture.js /absolute/new/path [healthy|degraded|down]");
}
fs.mkdirSync(root, { mode: 0o700 });
const helper = path.join(root, "helper");
const data = path.join(helper, "data");
fs.mkdirSync(data, { recursive: true, mode: 0o700 });
fs.writeFileSync(path.join(helper, "cli.js"), "// fixture only\n");
fs.writeFileSync(path.join(helper, "config.json"), JSON.stringify({ targetUuid: "11111111-1111-4111-8111-111111111111" }));
fs.writeFileSync(path.join(data, "watch.lock"), JSON.stringify({ pid: 1 }));
const now = Date.now();
const stamp = (offset = 0) => new Date(now - offset).toISOString();
fs.writeFileSync(path.join(data, "monitor-state.json"), JSON.stringify({
  version: 1, state, reason: state === "healthy" ? "none" : "page-missing",
  updated_at: stamp(), last_healthy_at: stamp(30000),
  gap_started_at: state === "healthy" ? null : stamp(30000),
  last_gap_duration_ms: 4000, down_reported: state === "down", last_alert: { down: 0, recovered: 0 }
}));
const db = new DatabaseSync(path.join(data, "history.sqlite"));
try {
  db.exec(`CREATE TABLE events (nonce TEXT PRIMARY KEY, observed_at TEXT, event_type TEXT, is_target INTEGER,
    identity_basis TEXT, confidence TEXT, hook TEXT, contact_uuid TEXT);
    CREATE TABLE triggers (attempt_id TEXT, status TEXT, observed_at TEXT, event_type TEXT, nonce TEXT,
      trigger_kind TEXT, exit_code INTEGER, duration_ms INTEGER);
    CREATE TABLE health (id TEXT PRIMARY KEY, observed_at TEXT, health TEXT, target_type TEXT, state TEXT,
      reason TEXT, transition TEXT, gap_duration_ms INTEGER, duration_ms INTEGER, exit_code INTEGER);`);
  const event = db.prepare("INSERT INTO events VALUES (?, ?, ?, ?, ?, ?, ?, NULL)");
  event.run("fixture-1", stamp(12000), "chat", 1, "uuid-candidate", "hook-observed", "page-show-notification");
  event.run("fixture-2", stamp(9000), "snap", 1, "uuid-candidate", "hook-observed", "page-show-notification");
  db.prepare("INSERT INTO triggers VALUES (?, ?, ?, ?, ?, ?, ?, ?)").run("fixture-t", "success", stamp(11000), "chat", "fixture-1", "shortcut", 0, 100);
  db.prepare("INSERT INTO health VALUES (?, ?, ?, NULL, NULL, NULL, NULL, ?, NULL, NULL)").run("fixture-h", stamp(30000), "gap-recovered", 4000);
} finally { db.close(); }
console.log(`Created simulated fixture at ${root}`);
