"use strict";

const fs = require("node:fs");
const path = require("node:path");
const crypto = require("node:crypto");
const readline = require("node:readline");
const { EVENT_TYPES, UUID, historyAccepts } = require("./config");
const { shape } = require("./lib");

const HEALTH = new Set(["cdp-connected", "target-attached", "hook-installed", "hook-unavailable",
  "hook-install-failed", "invalid-cdp-message", "target-error", "target-scan-failed",
  "invalid-hook-report", "hook-report-failed", "disconnected", "history-error", "watcher-stopped",
  "watcher-started", "watcher-restarted", "gap-started", "gap-down", "gap-recovered", "gap-reason-changed",
  "alert-started", "alert-dry-run", "alert-success", "alert-failure", "alert-timeout",
  "alert-queued", "alert-superseded", "alert-skipped-cooldown",
  "page-crashed", "browser-cache-recovered", "browser-recovery-failed"]);
const HOOKS = new Set(["page-notification", "page-show-notification", "worker-show-notification"]);
const IDENTITIES = new Set(["uuid-candidate", "display-name", "unconfirmed"]);
const TRIGGER_STATUSES = new Set(["started", "dry_run", "success", "failure", "timeout",
  "skipped_cooldown", "skipped_overlap", "skipped_duplicate", "state_error"]);
const timestamp = (value) => typeof value === "string" && /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z$/.test(value) && !Number.isNaN(Date.parse(value));

function sanitized(record, targetUuid = "") {
  if (!record || !timestamp(record.observed_at)) return null;
  if (record.record_type === "event") {
    if (!EVENT_TYPES.includes(record.event_type) || typeof record.is_target !== "boolean" ||
        !IDENTITIES.has(record.identity_basis) || record.source !== "cdp-notification" ||
        record.confidence !== "hook-observed" || !UUID.test(record.nonce) || !HOOKS.has(record.hook)) return null;
    return {
      record_type: "event", observed_at: record.observed_at, event_type: record.event_type,
      is_target: record.is_target, identity_basis: record.identity_basis, confidence: record.confidence,
      hook: record.hook, nonce: record.nonce.toLowerCase(),
      contact_uuid: record.is_target && record.identity_basis === "uuid-candidate" && UUID.test(targetUuid) ? targetUuid.toLowerCase() : null
    };
  }
  if (record.record_type === "health" && HEALTH.has(record.health)) {
    const targetType = ["page", "service_worker"].includes(record.target_type) ? record.target_type : null;
    const id = typeof record.nonce === "string" && UUID.test(record.nonce) ? record.nonce.toLowerCase() :
      crypto.createHash("sha256").update(JSON.stringify([record.observed_at, record.health, targetType])).digest("hex");
    const state = ["healthy", "degraded", "down"].includes(record.state) ? record.state : null;
    const reason = ["none", "debug-port-unreachable", "page-missing", "page-unattached", "watcher-stopped", "watcher-unresponsive"].includes(record.reason) ? record.reason : null;
    const transition = ["down", "recovered"].includes(record.transition) ? record.transition : null;
    const gap = Number.isSafeInteger(record.gap_duration_ms) && record.gap_duration_ms >= 0 ? record.gap_duration_ms : null;
    const duration = Number.isSafeInteger(record.duration_ms) && record.duration_ms >= 0 ? record.duration_ms : null;
    const exit = Number.isInteger(record.exit_code) ? record.exit_code : null;
    return { record_type: "health", observed_at: record.observed_at, health: record.health, target_type: targetType,
      id, state, reason, transition, gap_duration_ms: gap, duration_ms: duration, exit_code: exit };
  }
  if (record.record_type === "trigger" && UUID.test(record.attempt_id) && UUID.test(record.nonce) &&
      EVENT_TYPES.includes(record.event_type) && ["shortcut", "script"].includes(record.trigger_kind) &&
      TRIGGER_STATUSES.has(record.status) &&
      (record.exit_code === null || Number.isInteger(record.exit_code)) &&
      (record.duration_ms === null || (Number.isSafeInteger(record.duration_ms) && record.duration_ms >= 0))) {
    return { record_type: "trigger", observed_at: record.observed_at, event_type: record.event_type,
      nonce: record.nonce.toLowerCase(), attempt_id: record.attempt_id.toLowerCase(),
      trigger_kind: record.trigger_kind, status: record.status, exit_code: record.exit_code, duration_ms: record.duration_ms };
  }
  return null;
}

class History {
  constructor(filename, retentionDays) {
    const { DatabaseSync } = require("node:sqlite");
    fs.mkdirSync(path.dirname(filename), { recursive: true, mode: 0o700 });
    const fd = fs.openSync(filename, "a", 0o600);
    try { fs.fchmodSync(fd, 0o600); } finally { fs.closeSync(fd); }
    this.db = new DatabaseSync(filename);
    try {
      this.db.exec("PRAGMA busy_timeout=1000; PRAGMA journal_mode=WAL;");
      const version = this.db.prepare("PRAGMA user_version").get().user_version;
      if (version > 2) throw new Error(`Unsupported history schema version ${version}.`);
      if (version === 0) this.db.exec(`
        BEGIN;
        CREATE TABLE events (nonce TEXT PRIMARY KEY, observed_at TEXT NOT NULL, event_type TEXT NOT NULL,
          is_target INTEGER NOT NULL, identity_basis TEXT NOT NULL, confidence TEXT NOT NULL,
          hook TEXT NOT NULL, contact_uuid TEXT);
        CREATE TABLE health (id TEXT PRIMARY KEY, observed_at TEXT NOT NULL, health TEXT NOT NULL, target_type TEXT);
        CREATE TABLE triggers (attempt_id TEXT NOT NULL, status TEXT NOT NULL, observed_at TEXT NOT NULL,
          event_type TEXT NOT NULL, nonce TEXT NOT NULL, trigger_kind TEXT NOT NULL,
          exit_code INTEGER, duration_ms INTEGER, PRIMARY KEY (attempt_id, status));
        PRAGMA user_version=1;
        COMMIT;
      `);
      if (version < 2) this.db.exec(`
        BEGIN;
        ALTER TABLE health ADD COLUMN state TEXT;
        ALTER TABLE health ADD COLUMN reason TEXT;
        ALTER TABLE health ADD COLUMN transition TEXT;
        ALTER TABLE health ADD COLUMN gap_duration_ms INTEGER;
        ALTER TABLE health ADD COLUMN duration_ms INTEGER;
        ALTER TABLE health ADD COLUMN exit_code INTEGER;
        PRAGMA user_version=2;
        COMMIT;
      `);
      this.retentionDays = retentionDays;
      this.lastPrune = 0;
      this.prune();
    } catch (error) {
      this.db.close();
      throw error;
    }
  }

  prune(now = Date.now()) {
    const cutoff = new Date(now - this.retentionDays * 86400000).toISOString();
    for (const table of ["events", "health", "triggers"]) {
      this.db.prepare(`DELETE FROM ${table} WHERE observed_at < ?`).run(cutoff);
    }
    this.lastPrune = now;
  }

  insert(record, targetUuid = "") {
    const safe = sanitized(record, targetUuid);
    if (!safe) throw new Error("Invalid or unsupported history record.");
    if (Date.now() - this.lastPrune >= 86400000) this.prune();
    if (Date.parse(safe.observed_at) < Date.now() - this.retentionDays * 86400000) return false;
    if (safe.record_type === "event") return this.db.prepare(
      "INSERT OR IGNORE INTO events VALUES (?, ?, ?, ?, ?, ?, ?, ?)"
    ).run(safe.nonce, safe.observed_at, safe.event_type, Number(safe.is_target), safe.identity_basis,
      safe.confidence, safe.hook, safe.contact_uuid).changes > 0;
    if (safe.record_type === "health") return this.db.prepare(
      "INSERT OR IGNORE INTO health VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)"
    ).run(safe.id, safe.observed_at, safe.health, safe.target_type, safe.state, safe.reason,
      safe.transition, safe.gap_duration_ms, safe.duration_ms, safe.exit_code).changes > 0;
    return this.db.prepare("INSERT OR IGNORE INTO triggers VALUES (?, ?, ?, ?, ?, ?, ?, ?)").run(
      safe.attempt_id, safe.status, safe.observed_at, safe.event_type, safe.nonce,
      safe.trigger_kind, safe.exit_code, safe.duration_ms).changes > 0;
  }

  list(limit = 100) {
    const events = this.db.prepare("SELECT 'event' AS record_type, 'cdp-notification' AS source, observed_at, event_type, is_target, identity_basis, confidence, hook, nonce, contact_uuid FROM events ORDER BY observed_at DESC LIMIT ?").all(limit);
    const health = this.db.prepare("SELECT 'health' AS record_type, observed_at, health, target_type, id, state, reason, transition, gap_duration_ms, duration_ms, exit_code FROM health ORDER BY observed_at DESC LIMIT ?").all(limit);
    const triggers = this.db.prepare("SELECT 'trigger' AS record_type, observed_at, event_type, nonce, attempt_id, trigger_kind, status, exit_code, duration_ms FROM triggers ORDER BY observed_at DESC LIMIT ?").all(limit);
    return [...events.map((event) => ({ ...event, is_target: Boolean(event.is_target) })), ...health, ...triggers]
      .sort((a, b) => b.observed_at.localeCompare(a.observed_at)).slice(0, limit < 0 ? undefined : limit);
  }

  close() { this.db.close(); }
}

async function importJsonl(history, filename, config) {
  let inserted = 0;
  let skipped = 0;
  let lineNumber = 0;
  const lines = readline.createInterface({ input: fs.createReadStream(filename), crlfDelay: Infinity });
  for await (const line of lines) {
    lineNumber++;
    if (!line.trim()) continue;
    let record;
    try { record = JSON.parse(line); } catch { throw new Error(`Invalid JSON on line ${lineNumber}.`); }
    if (!sanitized(record)) throw new Error(`Invalid history record on line ${lineNumber}.`);
    if (!historyAccepts(record, config.history)) { skipped++; continue; }
    // Historical records do not prove which configured UUID was in use at the time.
    if (history.insert(record)) inserted++; else skipped++;
  }
  return { inserted, skipped };
}

function toCsv(records) {
  const fields = ["record_type", "observed_at", "event_type", "is_target", "identity_basis", "confidence",
    "hook", "health", "target_type", "trigger_kind",
    "status", "exit_code", "duration_ms", "state", "reason", "transition", "gap_duration_ms"];
  const cell = (value) => `"${String(value ?? "").replace(/"/g, '""')}"`;
  return `${fields.join(",")}\n${records.map((record) => fields.map((field) => cell(record[field])).join(",")).join("\n")}\n`;
}

function publicRecord(record) {
  const safe = sanitized(record);
  if (!safe) throw new Error("Local history contains an invalid record.");
  const { nonce, contact_uuid, attempt_id, id, ...output } = safe;
  if (record.record_type === "event" && record.shape) output.shape = shape(record);
  return output;
}

module.exports = { History, sanitized, importJsonl, toCsv, publicRecord };
