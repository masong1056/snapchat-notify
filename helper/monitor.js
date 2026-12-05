"use strict";

const fs = require("node:fs");
const path = require("node:path");
const os = require("node:os");
const crypto = require("node:crypto");
const { execFile } = require("node:child_process");

const STATES = new Set(["healthy", "degraded", "down"]);
const REASONS = new Set(["none", "debug-port-unreachable", "page-missing", "page-unattached", "watcher-stopped", "watcher-unresponsive"]);
const date = (value) => typeof value === "string" && /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z$/.test(value) && Number.isFinite(Date.parse(value));

function readState(file) {
  let state;
  try { state = JSON.parse(fs.readFileSync(file, "utf8")); } catch (error) {
    if (error.code === "ENOENT") return null;
    throw new Error("Cannot read monitor state.");
  }
  if (!state || state.version !== 1 || !STATES.has(state.state) || !REASONS.has(state.reason) ||
      !date(state.updated_at) || (state.last_healthy_at !== null && !date(state.last_healthy_at)) ||
      (state.gap_started_at !== null && !date(state.gap_started_at)) ||
      (state.last_gap_duration_ms !== null && (!Number.isSafeInteger(state.last_gap_duration_ms) || state.last_gap_duration_ms < 0)) ||
      typeof state.down_reported !== "boolean" ||
      !state.last_alert || ["down", "recovered"].some((key) => !Number.isSafeInteger(state.last_alert[key]) || state.last_alert[key] < 0)) {
    throw new Error("Invalid monitor state.");
  }
  return state;
}

function writeState(file, state) {
  fs.mkdirSync(path.dirname(file), { recursive: true, mode: 0o700 });
  const tmp = `${file}.${crypto.randomUUID()}.tmp`;
  try {
    fs.writeFileSync(tmp, JSON.stringify(state), { flag: "wx", mode: 0o600 });
    fs.renameSync(tmp, file);
  } catch (error) {
    try { fs.unlinkSync(tmp); } catch (cleanup) { if (cleanup.code !== "ENOENT") console.error("Could not remove temporary monitor state."); }
    throw error;
  }
}

function statusFromState(state, running, now = Date.now(), gapSeconds = 120) {
  if (!state) return { connection: "down", reason: "watcher-stopped", last_healthy_at: null,
    gap_started_at: null, gap_duration_ms: null, last_gap_duration_ms: null, signed_in: "unknown" };
  const stale = now - Date.parse(state.updated_at) > 20000;
  const runningState = running && !stale;
  const start = state.gap_started_at || (!runningState ? state.updated_at : null);
  const duration = start ? Math.max(0, now - Date.parse(start)) : null;
  const connection = runningState ? state.state : !running ? "down" :
    duration >= gapSeconds * 1000 ? "down" : "degraded";
  return {
    connection, reason: runningState ? state.reason : !running ? "watcher-stopped" : "watcher-unresponsive",
    last_healthy_at: state.last_healthy_at, gap_started_at: start,
    gap_duration_ms: duration, last_gap_duration_ms: state.last_gap_duration_ms, signed_in: "unknown"
  };
}

class GapMonitor {
  constructor({ config, stateFile, record, execute = execFile, now = Date.now }) {
    this.config = config;
    this.stateFile = stateFile;
    this.record = record;
    this.execute = execute;
    this.now = now;
    this.pending = null;
    this.queued = null;
    const previous = readState(stateFile);
    const timestamp = new Date(now()).toISOString();
    this.state = {
      version: 1, state: "degraded", reason: "debug-port-unreachable", updated_at: timestamp,
      last_healthy_at: previous?.last_healthy_at || null,
      gap_started_at: previous?.gap_started_at || previous?.updated_at || timestamp,
      last_gap_duration_ms: previous?.last_gap_duration_ms ?? null,
      down_reported: previous?.down_reported || false,
      last_alert: previous?.last_alert || { down: 0, recovered: 0 }
    };
    this.emit(previous ? "watcher-restarted" : "watcher-started");
    if (!previous || !previous.gap_started_at) this.emit("gap-started");
    this.tick();
  }

  emit(health, fields = {}) {
    this.record({ record_type: "health", observed_at: new Date(this.now()).toISOString(), health,
      state: this.state.state, reason: this.state.reason, ...fields });
  }

  update(healthy, reason) {
    if (!healthy && !REASONS.has(reason)) throw new Error("Invalid monitor reason.");
    const now = this.now();
    if (!this.state.gap_started_at && now - Date.parse(this.state.updated_at) > 20000) this.tick();
    if (healthy) {
      if (this.state.gap_started_at) {
        const duration = Math.max(0, now - Date.parse(this.state.gap_started_at));
        const wasDown = this.state.down_reported;
        this.state.state = "healthy";
        this.state.reason = "none";
        this.state.last_gap_duration_ms = duration;
        this.state.gap_started_at = null;
        this.state.last_healthy_at = new Date(now).toISOString();
        this.state.down_reported = false;
        this.emit("gap-recovered", { gap_duration_ms: duration });
        this.save();
        if (wasDown) this.alert("recovered");
      } else {
        this.state.state = "healthy";
        this.state.reason = "none";
      }
    } else {
      if (!this.state.gap_started_at) {
        this.state.gap_started_at = new Date(now).toISOString();
        this.state.down_reported = false;
        this.state.state = "degraded";
        this.state.reason = reason;
        this.emit("gap-started");
      }
      if (this.state.reason !== reason) {
        this.state.reason = reason;
        this.emit("gap-reason-changed");
      }
    }
    this.tick();
  }

  tick() {
    const now = this.now();
    if (!this.state.gap_started_at && now - Date.parse(this.state.updated_at) > 20000) {
      this.state.gap_started_at = this.state.updated_at;
      this.state.state = "degraded";
      this.state.reason = "watcher-unresponsive";
      this.state.down_reported = false;
      this.emit("gap-started");
    }
    if (this.state.gap_started_at) {
      const duration = Math.max(0, now - Date.parse(this.state.gap_started_at));
      if (duration >= this.config.gapSeconds * 1000) {
        this.state.state = "down";
        if (!this.state.down_reported) {
          this.state.down_reported = true;
          this.emit("gap-down", { gap_duration_ms: duration });
          this.save();
          this.alert("down");
        }
      } else this.state.state = "degraded";
    } else {
      this.state.state = "healthy";
      this.state.last_healthy_at = new Date(now).toISOString();
    }
    this.save();
  }

  save() {
    this.state.updated_at = new Date(this.now()).toISOString();
    writeState(this.stateFile, this.state);
  }

  alert(transition) {
    const cfg = this.config.alerts;
    if (!cfg.enabled) return;
    const now = this.now();
    if (this.pending) {
      if (this.queued) this.emit("alert-superseded", { transition: this.queued });
      this.queued = transition;
      this.emit("alert-queued", { transition });
      return;
    }
    if (this.state.last_alert[transition] && now - this.state.last_alert[transition] < cfg.cooldownSeconds * 1000) {
      this.emit("alert-skipped-cooldown", { transition });
      return;
    }
    this.state.last_alert[transition] = now;
    this.save();
    if (cfg.dryRun) { this.emit("alert-dry-run", { transition }); return; }
    this.emit("alert-started", { transition });
    let resolvePending;
    this.pending = new Promise((resolve) => { resolvePending = resolve; });
    const message = transition === "down" ? "Snapchat monitor unavailable." : "Snapchat monitor connection recovered.";
    const source = `display notification "${message}" with title "Snapchat monitor"`;
    const finish = (error) => {
      const health = !error ? "alert-success" : error.killed && error.signal === "SIGKILL" ? "alert-timeout" : "alert-failure";
      try { this.emit(health, { transition, duration_ms: Math.max(0, this.now() - now),
        exit_code: !error ? 0 : Number.isInteger(error.code) ? error.code : null }); } catch {
        console.error("Cannot write alert outcome to local JSONL.");
        process.exitCode = 1;
      } finally {
        this.pending = null;
        resolvePending();
        const queued = this.queued;
        this.queued = null;
        if (queued) {
          try { this.alert(queued); } catch {
            console.error("Cannot start queued monitor alert.");
            process.exitCode = 1;
          }
        }
      }
    };
    let child;
    try {
      child = this.execute("/usr/bin/osascript", ["-e", source], {
        env: { HOME: os.homedir(), PATH: "/usr/bin:/bin:/usr/sbin:/sbin", TMPDIR: os.tmpdir() },
        timeout: cfg.timeoutSeconds * 1000, killSignal: "SIGKILL", maxBuffer: 65536
      }, finish);
    } catch (error) { finish(error); return; }
    if (child.stdin) {
      child.stdin.on("error", (error) => { if (error.code !== "EPIPE") console.error("Could not close alert stdin."); });
      child.stdin.end();
    }
  }

  stop() {
    if (!this.state.gap_started_at) this.state.gap_started_at = new Date(this.now()).toISOString();
    this.state.state = "down";
    this.state.reason = "watcher-stopped";
    this.emit("watcher-stopped");
    this.save();
  }

  async drain() { while (this.pending) await this.pending; }
}

module.exports = { GapMonitor, readState, statusFromState };
