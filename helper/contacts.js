"use strict";

const fs = require("node:fs");
const path = require("node:path");
const crypto = require("node:crypto");
const { UUID } = require("./config");

const DURATIONS = new Set([600000, 3600000, 86400000]);
const RETENTION = 14 * 86400000;
const uuidInText = /[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/i;
const handlePattern = /^[0-9a-f]{20}$/;
const targetKeyPattern = /^name:[0-9a-f]{64}$/;

function targetKey(config) {
  if (config.targetUuid) return config.targetUuid.toLowerCase();
  return `name:${crypto.createHash("sha256").update(config.targetName.trim().toLowerCase()).digest("hex")}`;
}

function targetKeys(config) {
  return Array.isArray(config.targets) ? config.targets.map((target) => target.uuid) : [targetKey(config)];
}

function name(value) {
  if (typeof value !== "string") throw new Error("Invalid contact name.");
  const result = value.trim().normalize("NFC");
  if (!result || result.length > 128 || /[\u0000-\u001f\u007f]/u.test(result) || uuidInText.test(result)) {
    throw new Error("Invalid contact name.");
  }
  return result;
}

function atomicState(filename, state) {
  fs.mkdirSync(path.dirname(filename), { recursive: true, mode: 0o700 });
  const temporary = path.join(path.dirname(filename), `.discovery-${crypto.randomBytes(12).toString("hex")}`);
  const fd = fs.openSync(temporary, "wx", 0o600);
  try {
    fs.writeFileSync(fd, `${JSON.stringify(state)}\n`);
    fs.fsyncSync(fd);
    fs.closeSync(fd);
    fs.renameSync(temporary, filename);
  } catch (error) {
    try { fs.closeSync(fd); } catch {}
    try { fs.unlinkSync(temporary); } catch (cleanup) { if (cleanup.code !== "ENOENT") throw cleanup; }
    throw error;
  }
}

function discoveryState(filename, now = Date.now()) {
  try {
    const info = fs.lstatSync(filename);
    if (!info.isFile() || info.isSymbolicLink() || info.size > 1024) return null;
    const state = JSON.parse(fs.readFileSync(filename, "utf8"));
    if (!state || Object.keys(state).sort().join(",") !== "expires,started,version" ||
        state.version !== 1 || !Number.isSafeInteger(state.started) || !Number.isSafeInteger(state.expires) ||
        !DURATIONS.has(state.expires - state.started) || now < state.started || now >= state.expires) return null;
    return state;
  } catch (error) {
    if (error.code === "ENOENT" || error instanceof SyntaxError) return null;
    throw error;
  }
}

function startDiscovery(filename, duration, now = Date.now()) {
  if (!DURATIONS.has(duration) || !Number.isSafeInteger(now)) throw new Error("Invalid discovery duration.");
  atomicState(filename, { version: 1, started: now, expires: now + duration });
}

function stopDiscovery(filename) {
  try { fs.unlinkSync(filename); } catch (error) { if (error.code !== "ENOENT") throw error; }
  try { fs.unlinkSync(path.join(path.dirname(filename), "contacts-discovery-diagnostic.json")); }
  catch (error) { if (error.code !== "ENOENT") throw error; }
}

class Contacts {
  constructor(filename, { busyTimeout = 3000 } = {}) {
    const { DatabaseSync } = require("node:sqlite");
    fs.mkdirSync(path.dirname(filename), { recursive: true, mode: 0o700 });
    const fd = fs.openSync(filename, fs.constants.O_RDWR | fs.constants.O_CREAT | fs.constants.O_NOFOLLOW, 0o600);
    try { fs.fchmodSync(fd, 0o600); } finally { fs.closeSync(fd); }
    this.db = new DatabaseSync(filename);
    try {
      if (!Number.isInteger(busyTimeout) || busyTimeout < 0 || busyTimeout > 3000) throw new Error("Invalid contacts timeout.");
      this.db.exec(`PRAGMA busy_timeout=${busyTimeout}; PRAGMA journal_mode=DELETE; PRAGMA secure_delete=ON; PRAGMA foreign_keys=ON;`);
      if (this.db.prepare("PRAGMA user_version").get().user_version > 1) throw new Error("Unsupported contacts schema.");
      this.db.exec(`BEGIN;
        CREATE TABLE IF NOT EXISTS contacts (
          handle TEXT PRIMARY KEY, candidate TEXT UNIQUE NOT NULL, nickname TEXT, pinned INTEGER NOT NULL DEFAULT 0,
          first_seen TEXT, last_seen TEXT, seen_count INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE IF NOT EXISTS observations (
          handle TEXT NOT NULL REFERENCES contacts(handle) ON DELETE CASCADE,
          name TEXT NOT NULL, last_seen TEXT NOT NULL, seen_count INTEGER NOT NULL,
          PRIMARY KEY(handle, name)
        );
        CREATE TABLE IF NOT EXISTS event_labels (
          nonce TEXT PRIMARY KEY, handle TEXT NOT NULL REFERENCES contacts(handle) ON DELETE CASCADE,
          name TEXT NOT NULL, observed_at TEXT NOT NULL
        );
        PRAGMA user_version=1;
        COMMIT;`);
    } catch (error) { this.db.close(); throw error; }
  }
  close() { this.db.close(); }
  transaction(fn) {
    this.db.exec("BEGIN IMMEDIATE");
    try { const result = fn(); this.db.exec("COMMIT"); return result; }
    catch (error) { this.db.exec("ROLLBACK"); throw error; }
  }
  findOrCreate(candidate) {
    if (typeof candidate !== "string" || (!UUID.test(candidate) && !targetKeyPattern.test(candidate))) throw new Error("Invalid contact candidate.");
    candidate = candidate.toLowerCase();
    let row = this.db.prepare("SELECT handle FROM contacts WHERE candidate=?").get(candidate);
    if (!row) {
      const handle = crypto.randomBytes(10).toString("hex");
      this.db.prepare("INSERT INTO contacts(handle, candidate) VALUES (?, ?)").run(handle, candidate);
      row = { handle };
    }
    return row.handle;
  }
  observe(candidate, title, now = Date.now()) {
    const observed = name(title);
    const stamp = new Date(now).toISOString();
    this.transaction(() => {
      const handle = this.findOrCreate(candidate);
      this.db.prepare(`UPDATE contacts SET first_seen=COALESCE(first_seen, ?), last_seen=?, seen_count=seen_count+1
        WHERE handle=?`).run(stamp, stamp, handle);
      this.db.prepare(`INSERT INTO observations(handle,name,last_seen,seen_count) VALUES(?,?,?,1)
        ON CONFLICT(handle,name) DO UPDATE SET last_seen=excluded.last_seen, seen_count=seen_count+1`)
        .run(handle, observed, stamp);
    });
  }
  nicknameCurrent(candidate, nickname) {
    const label = name(nickname);
    this.transaction(() => {
      const handle = this.findOrCreate(candidate);
      this.db.prepare("UPDATE contacts SET nickname=?, pinned=1 WHERE handle=?").run(label, handle);
    });
  }
  rename(handle, nickname) {
    if (!handlePattern.test(handle)) throw new Error("Invalid contact handle.");
    const result = this.db.prepare("UPDATE contacts SET nickname=?, pinned=1 WHERE handle=?").run(name(nickname), handle);
    if (result.changes !== 1) throw new Error("Contact no longer exists.");
  }
  pin(handle) {
    if (!handlePattern.test(handle)) throw new Error("Invalid contact handle.");
    if (this.db.prepare("UPDATE contacts SET pinned=1 WHERE handle=?").run(handle).changes !== 1) {
      throw new Error("Contact no longer exists.");
    }
  }
  prune(target, now = Date.now(), historyRetentionDays = 30) {
    const cutoff = new Date(now - RETENTION).toISOString();
    const targets = (Array.isArray(target) ? target : [target]).filter((item) => typeof item === "string").map((item) => item.toLowerCase());
    this.db.prepare(`DELETE FROM contacts WHERE pinned=0 AND nickname IS NULL AND candidate NOT IN (${targets.map(() => "?").join(",") || "NULL"}) AND last_seen<?`)
      .run(...targets, cutoff);
    this.db.prepare("DELETE FROM event_labels WHERE observed_at<?")
      .run(new Date(now - historyRetentionDays * 86400000).toISOString());
  }
  labelEvent(candidate, record) {
    if ((!UUID.test(candidate) && !targetKeyPattern.test(candidate)) || !UUID.test(record.nonce) || typeof record.observed_at !== "string") return;
    this.db.prepare(`INSERT OR IGNORE INTO event_labels(nonce,handle,name,observed_at)
      SELECT ?, c.handle, COALESCE(c.nickname,
        (SELECT name FROM observations o WHERE o.handle=c.handle ORDER BY last_seen DESC, name LIMIT 1)), ?
      FROM contacts c WHERE c.candidate=? AND (c.nickname IS NOT NULL OR EXISTS
        (SELECT 1 FROM observations o WHERE o.handle=c.handle))`).run(record.nonce, record.observed_at, candidate.toLowerCase());
  }
  forget(handle) {
    if (!handlePattern.test(handle)) throw new Error("Invalid contact handle.");
    const result = this.db.prepare("DELETE FROM contacts WHERE handle=?").run(handle);
    if (result.changes !== 1) throw new Error("Contact no longer exists.");
    this.db.exec("VACUUM");
  }
  forgetAll() {
    this.db.exec("DELETE FROM contacts; VACUUM");
  }
  list(target, now = Date.now(), historyRetentionDays = 30) {
    this.prune(target, now, historyRetentionDays);
    const targets = (Array.isArray(target) ? target : [target]).map((item) => item.toLowerCase());
    const contacts = this.db.prepare(`SELECT handle,nickname,last_seen,seen_count,candidate IN (${targets.map(() => "?").join(",") || "NULL"}) AS selected,
      (SELECT name FROM observations o WHERE o.handle=c.handle ORDER BY last_seen DESC, name LIMIT 1) AS observed_name,
      (SELECT count(*) FROM observations o WHERE o.handle=c.handle) AS observed_names
      FROM contacts c ORDER BY COALESCE(nickname, observed_name, '') COLLATE NOCASE, last_seen DESC`).all(...targets);
    const names = new Map();
    const observed = this.db.prepare("SELECT handle,name FROM observations").all();
    const observationsByName = new Map();
    for (const item of observed) {
      const key = item.name.normalize("NFC").toLocaleLowerCase("en-US");
      if (!observationsByName.has(key)) observationsByName.set(key, new Set());
      observationsByName.get(key).add(item.handle);
    }
    for (const contact of contacts) {
      const display = contact.nickname || contact.observed_name || "Unnamed target";
      const key = display.normalize("NFC").toLocaleLowerCase("en-US");
      names.set(key, (names.get(key) || 0) + 1);
    }
    return contacts.map((contact) => {
      const displayName = contact.nickname || contact.observed_name || "Unnamed target";
      return { handle: contact.handle, displayName, lastSeen: contact.last_seen, count: contact.seen_count,
        selected: Boolean(contact.selected), multipleNames: contact.observed_names > 1,
        duplicateName: names.get(displayName.normalize("NFC").toLocaleLowerCase("en-US")) > 1 ||
          observed.some((item) => item.handle === contact.handle &&
            observationsByName.get(item.name.normalize("NFC").toLocaleLowerCase("en-US")).size > 1) };
    });
  }
}

const diagnosticReasons = new Set(["recorded", "invalid_tag", "tag_conflicts_target",
  "target_uuid_not_observed", "invalid_title", "storage_error"]);
function validDiagnostic(value) {
  return value && typeof value === "object" &&
    value.discovery_active === true && typeof value.is_target === "boolean" &&
    ["zero", "one", "multiple", "invalid"].includes(value.tag_candidates) &&
    typeof value.tag_matches_target === "boolean" &&
    typeof value.uuid_matches_target === "boolean" && diagnosticReasons.has(value.reason);
}
function readDiscoveryDiagnostic(filename, state) {
  if (!state) return { target: null, non_target: null };
  try {
    const info = fs.lstatSync(filename);
    if (!info.isFile() || info.isSymbolicLink() || info.size > 4096) throw new Error("Invalid discovery diagnostic.");
    const value = JSON.parse(fs.readFileSync(filename, "utf8"));
    if (value.version !== 1 || value.started !== state.started) return { target: null, non_target: null };
    const result = {};
    for (const key of ["target", "non_target"]) {
      const item = value[key];
      if (item == null) { result[key] = null; continue; }
      if (!validDiagnostic(item) || item.is_target !== (key === "target")) throw new Error("Invalid discovery diagnostic.");
      result[key] = { discovery_active: true, is_target: item.is_target, tag_candidates: item.tag_candidates,
        tag_matches_target: item.tag_matches_target, uuid_matches_target: item.uuid_matches_target, reason: item.reason };
    }
    return result;
  } catch (error) {
    if (error.code === "ENOENT") return { target: null, non_target: null };
    throw new Error("Discovery diagnostic unavailable.");
  }
}

function observeNotification(payload, target, contactsFile, discoveryFile, retentionDays, now = Date.now(), isTarget = false,
                             diagnosticFile = null, protectedTargets = target) {
  const state = discoveryState(discoveryFile, now);
  if (!state) return false;
  const targets = (Array.isArray(target) ? target : [target]).filter((item) => typeof item === "string" && UUID.test(item))
    .map((item) => item.toLowerCase());
  const tags = payload.tagUuids;
  const tagCount = !Array.isArray(tags) ? "invalid" : tags.length === 0 ? "zero" : tags.length === 1 ? "one" : "multiple";
  const tagMatches = tagCount === "one" && typeof tags[0] === "string" && UUID.test(tags[0]) &&
    targets.includes(tags[0].toLowerCase());
  const matchedTargets = targets.filter((candidate) => Array.isArray(payload.uuids) &&
    payload.uuids.some((id) => typeof id === "string" && UUID.test(id) && id.toLowerCase() === candidate));
  const uuidMatches = matchedTargets.length === 1;
  let reason;
  try {
    let candidate;
    if (isTarget) {
      if (!uuidMatches) reason = "target_uuid_not_observed";
      else candidate = matchedTargets[0];
    } else if (tagCount !== "one" || typeof tags[0] !== "string" || !UUID.test(tags[0])) {
      reason = "invalid_tag";
    } else if (tagMatches) {
      reason = "tag_conflicts_target";
    } else candidate = tags[0];
    if (!reason) {
      let title;
      try { title = name(payload.title); } catch { reason = "invalid_title"; }
      if (!reason) {
        const contacts = new Contacts(contactsFile, { busyTimeout: 100 });
        try { contacts.prune(protectedTargets, now, retentionDays); contacts.observe(candidate, title, now); }
        finally { contacts.close(); }
        reason = "recorded";
      }
    }
  } catch {
    reason = "storage_error";
    console.error("Contact discovery is unavailable; no contact was recorded.");
  }
  if (diagnosticFile) {
    try {
      const previous = readDiscoveryDiagnostic(diagnosticFile, state);
      previous[isTarget ? "target" : "non_target"] = { discovery_active: true, is_target: isTarget,
        tag_candidates: tagCount, tag_matches_target: Boolean(tagMatches),
        uuid_matches_target: Boolean(uuidMatches), reason };
      atomicState(diagnosticFile, { version: 1, started: state.started, ...previous });
    } catch { console.error("Contact discovery diagnostic is unavailable."); }
  }
  return true;
}

// Read-only: the nickname the owner typed for each requested candidate (lower-case UUID or name key).
// Never the observed Snapchat name. Returns an empty map when the file is missing or unreadable.
function readNicknames(file, candidates) {
  const result = new Map();
  try {
    const info = fs.lstatSync(file);
    if (!info.isFile() || info.isSymbolicLink() || candidates.length === 0) return result;
    const { DatabaseSync } = require("node:sqlite");
    const db = new DatabaseSync(file, { readOnly: true });
    try {
      db.exec("PRAGMA busy_timeout=200");
      const find = db.prepare("SELECT nickname FROM contacts WHERE candidate=?");
      for (const candidate of candidates) {
        const row = find.get(String(candidate).toLowerCase());
        if (row && typeof row.nickname === "string" && row.nickname.trim()) result.set(candidate, row.nickname);
      }
    } finally { db.close(); }
  } catch { /* no nicknames available */ }
  return result;
}

module.exports = { Contacts, readNicknames, discoveryState, startDiscovery, stopDiscovery, name, observeNotification, targetKey, targetKeys, readDiscoveryDiagnostic };
