"use strict";

const fs = require("node:fs");
const path = require("node:path");
const os = require("node:os");
const crypto = require("node:crypto");
const { execFile } = require("node:child_process");
const { EVENT_TYPES, UUID, effectiveActions } = require("./config");

function cleanSender(sender) {
  if (typeof sender !== "string") return "";
  return Array.from(sender.replace(/[\u0000-\u001f\u007f-\u009f\u061c\u200e\u200f\u202a-\u202e\u2066-\u2069]/g, "")).slice(0, 256).join("").trim();
}

// A script that other users could have replaced must not run automatically. Scripts saved as actions are
// checked; the single script of an older configuration keeps its previous behavior.
function scriptProblem(file, uid = process.getuid?.()) {
  try {
    const info = fs.statSync(file);
    const folder = fs.statSync(path.dirname(file));
    if (!info.isFile() || !(info.mode & 0o100)) return "not an executable file";
    if (uid !== undefined && info.uid !== uid && info.uid !== 0) return "owned by another user";
    if (info.mode & 0o022) return "writable by other users";
    if (folder.mode & 0o022 && !(folder.mode & 0o1000)) return "in a folder others can change";
    return null;
  } catch { return "not found"; }
}

function shortcutInput(event, fields, sender) {
  const input = {};
  if (fields.includes("sender") && typeof sender === "string") {
    const name = cleanSender(sender);
    if (name) input.sender = name;
  }
  if (fields.includes("activity")) {
    input.activity = { chat: "Chat", snap: "Snap", calling: "Call", missed_call: "Missed call",
      typing: "Typing", unrecognized: "Other activity" }[event.event_type];
  }
  if (fields.includes("time")) input.time = event.observed_at;
  return JSON.stringify(input);
}

class Triggers {
  constructor(config, stateFile, record, execute = execFile) {
    this.config = config;
    this.stateFile = stateFile;
    this.record = record;
    this.execute = execute;
    this.running = new Set();
    this.pending = new Set();
    this.state = { nonces: [], lastByType: {} };
    if (config.trigger.enabled) this.load();
  }

  load() {
    try {
      const state = JSON.parse(fs.readFileSync(this.stateFile, "utf8"));
      if (!state || !Array.isArray(state.nonces) || state.nonces.some((n) => typeof n !== "string" || !UUID.test(n)) ||
          !state.lastByType || typeof state.lastByType !== "object" || Array.isArray(state.lastByType) ||
          Object.entries(state.lastByType).some(([key, value]) => !EVENT_TYPES.includes(key) || !Number.isSafeInteger(value) || value < 0)) {
        throw new Error("Invalid trigger state.");
      }
      this.state = state;
      if (state.version === 2) {
        const validTimes = (value) => value && typeof value === "object" && !Array.isArray(value) &&
          Object.entries(value).every(([key, time]) => EVENT_TYPES.includes(key) && Number.isSafeInteger(time) && time >= 0);
        if (!/^[0-9a-f]{64}$/.test(state.secret) || !validTimes(state.legacyLastByType) ||
            !state.lastByTarget || typeof state.lastByTarget !== "object" || Array.isArray(state.lastByTarget) ||
            Object.keys(state.lastByTarget).length > 10 ||
            Object.entries(state.lastByTarget).some(([key, times]) => !/^[0-9a-f]{64}$/.test(key) || !validTimes(times))) {
          throw new Error("Invalid trigger state.");
        }
      } else if (state.version !== undefined) throw new Error("Invalid trigger state.");
    } catch (error) {
      if (error.code !== "ENOENT") throw new Error("Cannot read trigger state; refusing to run triggers.");
    }
  }

  save() {
    fs.mkdirSync(path.dirname(this.stateFile), { recursive: true, mode: 0o700 });
    const temporary = `${this.stateFile}.${crypto.randomUUID()}.tmp`;
    try {
      fs.writeFileSync(temporary, JSON.stringify(this.state), { flag: "wx", mode: 0o600 });
      fs.renameSync(temporary, this.stateFile);
    } catch (error) {
      try { fs.unlinkSync(temporary); } catch (cleanupError) { if (cleanupError.code !== "ENOENT") console.error("Could not remove temporary trigger state."); }
      throw error;
    }
  }

  emit(event, kind, status, attemptId, exitCode = null, duration = null) {
    this.record({
      record_type: "trigger", observed_at: new Date().toISOString(), event_type: event.event_type,
      nonce: event.nonce, attempt_id: attemptId, trigger_kind: kind, status,
      exit_code: exitCode, duration_ms: duration
    });
  }

  handle(event, sender, target) {
    const cfg = this.config.trigger;
    const multi = Array.isArray(this.config.targets);
    const confirmed = multi ? target && target.enabled && target.confirmed &&
      this.config.targets.some((item) => item === target) :
      this.config.targetUuid && this.config.confirmedTargetUuid === this.config.targetUuid;
    if (!cfg.enabled || event.record_type !== "event" || event.is_target !== true ||
        event.identity_basis !== "uuid-candidate" || !confirmed ||
        !this.config.history.eventTypes.includes(event.event_type) || !UUID.test(event.nonce)) return;
    const configured = effectiveActions(cfg).filter((action) => action.enabled);
    const accepts = (action) => (action.eventTypes ?? cfg.eventTypes).includes(event.event_type);
    if (!(configured.length ? configured.some(accepts) : cfg.eventTypes.includes(event.event_type))) return;
    const personUuid = multi ? target.uuid : this.config.targetUuid;
    const actions = configured.filter((action) => accepts(action) && (!action.person || action.person === personUuid)).map((action) => ({
      id: action.id, kind: action.kind, legacy: action.legacy, inputFields: action.inputFields, timeoutSeconds: action.timeoutSeconds,
      file: action.kind === "shortcut" ? "/usr/bin/shortcuts" : action.script,
      args: action.kind === "shortcut" ? ["run", "--", action.shortcut] : []
    }));
    const now = Date.now();
    if (multi && this.state.version !== 2) {
      this.state = { ...this.state, version: 2, secret: crypto.randomBytes(32).toString("hex"),
        legacyLastByType: { ...this.state.lastByType }, lastByTarget: {} };
    }
    const key = multi ? crypto.createHmac("sha256", this.state.secret).update(target.uuid).digest("hex") : null;
    const runningKey = (action) => multi ? `${key}:${action.id}` : action.id;
    const duplicate = this.state.nonces.includes(event.nonce);
    const last = multi ? Math.max(this.state.legacyLastByType[event.event_type] ?? 0,
      this.state.lastByTarget[key]?.[event.event_type] ?? 0) : this.state.lastByType[event.event_type] ?? 0;
    const cooling = now - last < cfg.cooldownSeconds * 1000;
    const runnable = actions.some((action) => !this.running.has(runningKey(action))) && this.running.size < 10;
    if (!duplicate) {
      const previous = this.state;
      this.state = { ...previous, nonces: [...previous.nonces, event.nonce].slice(-2000),
        lastByType: { ...previous.lastByType } };
      if (multi) {
        const keys = new Set(this.config.targets.map((item) => crypto.createHmac("sha256", this.state.secret).update(item.uuid).digest("hex")));
        this.state.lastByTarget = Object.fromEntries(Object.entries(previous.lastByTarget).filter(([item]) => keys.has(item)));
        if (!cooling && runnable) this.state.lastByTarget[key] = { ...this.state.lastByTarget[key], [event.event_type]: now };
      } else if (previous.version === 2 && !cooling && runnable) {
        this.state.legacyLastByType = { ...previous.legacyLastByType, [event.event_type]: now };
      }
      if (!cooling && runnable) this.state.lastByType[event.event_type] = now;
      try { this.save(); } catch {
        this.state = previous;
        for (const action of actions) this.emit(event, action.kind, "state_error", crypto.randomUUID());
        console.error("Cannot persist trigger state; refusing to run triggers.");
        return;
      }
    }
    for (const action of actions) {
      const id = crypto.randomUUID();
      if (duplicate) this.emit(event, action.kind, "skipped_duplicate", id);
      else if (cooling) this.emit(event, action.kind, "skipped_cooldown", id);
      else if (this.running.has(runningKey(action)) || this.running.size >= 10) this.emit(event, action.kind, "skipped_overlap", id);
      else if (cfg.dryRun) this.emit(event, action.kind, "dry_run", id);
      else if (action.kind === "script" && !action.legacy && scriptProblem(action.file)) {
        console.error("A script action was not run because its file is missing or unsafe.");
        this.emit(event, action.kind, "failure", id, null, 0);
      } else this.run(event, action, id, action.kind === "shortcut" && action.inputFields.length
        ? shortcutInput(event, action.inputFields, sender) : undefined, runningKey(action),
        action.kind === "script" && action.inputFields.includes("sender") ? cleanSender(sender) : "");
    }
  }

  run(event, action, id, input, runningKey = action.id ?? action.kind, scriptSender = "") {
    this.emit(event, action.kind, "started", id);
    this.running.add(runningKey);
    const start = Date.now();
    let resolvePending;
    let inputFailed = false;
    const pending = new Promise((resolve) => { resolvePending = resolve; });
    this.pending.add(pending);
    const finish = (error) => {
      const status = error?.killed && error.signal === "SIGKILL" ? "timeout" : error || inputFailed ? "failure" : "success";
      const exitCode = !error && !inputFailed ? 0 : Number.isInteger(error?.code) ? error.code : null;
      try {
        this.emit(event, action.kind, status, id, exitCode, Math.max(0, Date.now() - start));
      } catch {
        console.error("Cannot write trigger outcome to local JSONL.");
        process.exitCode = 1;
      } finally {
        this.running.delete(runningKey);
        this.pending.delete(pending);
        resolvePending();
      }
    };
    const env = {
      PATH: "/usr/bin:/bin:/usr/sbin:/sbin", HOME: os.homedir(), TMPDIR: os.tmpdir(),
      SNAP_EVENT_TYPE: event.event_type, SNAP_OBSERVED_AT: event.observed_at,
      SNAP_IS_TARGET: "true", SNAP_NONCE: event.nonce,
      ...(scriptSender ? { SNAP_SENDER: scriptSender } : {})
    };
    let child;
    try {
      child = this.execute(action.file, action.args, {
        env, timeout: (action.timeoutSeconds ?? this.config.trigger.timeoutSeconds) * 1000, killSignal: "SIGKILL", maxBuffer: 65536
      }, finish);
    } catch (error) {
      finish(error);
      return;
    }
    if (child.stdin) {
      child.stdin.on("error", (error) => {
        if (input !== undefined) inputFailed = true;
        if (input !== undefined || error.code !== "EPIPE") console.error("Could not write trigger input.");
      });
      child.stdin.end(input);
    } else if (input !== undefined) {
      inputFailed = true;
      console.error("Could not write trigger input.");
    }
  }

  async drain() { await Promise.all([...this.pending]); }
}

module.exports = { Triggers };
