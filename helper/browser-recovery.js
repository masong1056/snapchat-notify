"use strict";

// Recovery for a Snapchat tab that keeps crashing ("Aw, Snap! Error code: 5") in the dedicated Chrome.
// Only browser cache folders are ever moved. They are moved, not deleted, into a timestamped backup folder.
// Cookies, Local Storage, IndexedDB, Preferences and everything else that holds sign-in stay where they are.

const fs = require("node:fs");
const path = require("node:path");
const crypto = require("node:crypto");
const { spawnSync } = require("node:child_process");

const CHROME_LABEL = "com.snapchat-notify.chrome";
const CACHE_NAMES = ["Service Worker", "GPUCache", "Code Cache", "Cache", "GrShaderCache", "ShaderCache"];
const CACHE_PARENTS = ["Default", "."];
const STATE_FILE = "browser-recovery.json";
const CODES = ["ok", "not-managed", "not-owned", "stop-failed", "still-running", "move-failed", "start-failed", "rate-limited"];
const CRASH_WINDOW_MS = 10 * 60 * 1000;
const MIN_INTERVAL_MS = 30 * 60 * 1000;
const MAX_PER_DAY = 3;
const DAY_MS = 24 * 60 * 60 * 1000;
const sha256 = (value) => crypto.createHash("sha256").update(value).digest("hex");

function isDirectory(file) {
  try {
    const info = fs.lstatSync(file);
    return info.isDirectory() && !info.isSymbolicLink();
  } catch (error) {
    if (error.code === "ENOENT") return false;
    throw error;
  }
}

function stamp(date) {
  return date.toISOString().replace(/[-:]/g, "").replace(/\.\d+Z$/, "Z");
}

/**
 * Moves the cache folders out of the profile into <root>/cache-backups/<timestamp>. If any move fails, the folders
 * already moved are put back. Returns the number of folders moved. Never deletes anything.
 */
function moveCaches({ root, now = new Date() }) {
  const profile = path.join(root, "chrome-profile");
  if (!isDirectory(profile)) throw new Error("Browser profile not found.");
  const backups = path.join(root, "cache-backups");
  fs.mkdirSync(backups, { recursive: true, mode: 0o700 });
  if (!isDirectory(backups)) throw new Error("Backup folder is not a directory.");
  let folder = path.join(backups, stamp(now));
  for (let n = 2; fs.existsSync(folder); n++) folder = path.join(backups, `${stamp(now)}-${n}`);
  const plan = [];
  for (const parent of CACHE_PARENTS) {
    for (const name of CACHE_NAMES) {
      const source = path.join(profile, parent, name);
      if (isDirectory(source)) plan.push({ source, target: path.join(folder, parent === "." ? "profile" : parent, name) });
    }
  }
  if (!plan.length) return 0;
  fs.mkdirSync(folder, { mode: 0o700 });
  const done = [];
  try {
    for (const item of plan) {
      fs.mkdirSync(path.dirname(item.target), { recursive: true, mode: 0o700 });
      fs.renameSync(item.source, item.target);
      done.push(item);
    }
  } catch (error) {
    for (const item of done.reverse()) {
      try { if (!fs.existsSync(item.source)) fs.renameSync(item.target, item.source); } catch {}
    }
    throw error;
  }
  return plan.length;
}

function readState(file) {
  try {
    const info = fs.lstatSync(file);
    if (!info.isFile() || info.size > 4096) return null;
    const value = JSON.parse(fs.readFileSync(file, "utf8"));
    if (!value || value.version !== 1 || !["recovered", "failed"].includes(value.status) || !CODES.includes(value.code) ||
        !Number.isSafeInteger(value.at) || value.at < 0 || !Number.isSafeInteger(value.moved) || value.moved < 0 ||
        !Array.isArray(value.attempts) || value.attempts.length > 10 ||
        !value.attempts.every((item) => Number.isSafeInteger(item) && item >= 0)) return null;
    return value;
  } catch { return null; }
}

function writeState(file, state) {
  const temporary = `${file}.${process.pid}.tmp`;
  fs.mkdirSync(path.dirname(file), { recursive: true, mode: 0o700 });
  fs.writeFileSync(temporary, `${JSON.stringify(state)}\n`, { mode: 0o600 });
  fs.renameSync(temporary, file);
}

function launchctl(args, timeout = 30000) {
  const result = spawnSync("/bin/launchctl", args, { stdio: "ignore", timeout });
  return !result.error && result.status === 0;
}

/** Confirms the Chrome agent belongs to this managed install and uses the managed profile. Returns its plist path. */
function verifyOwnership({ root, dataDir, userHome }) {
  const plist = path.join(userHome, "Library", "LaunchAgents", `${CHROME_LABEL}.plist`);
  let manifest;
  try {
    const info = fs.lstatSync(path.join(dataDir, "agents.json"));
    if (!info.isFile()) return null;
    manifest = JSON.parse(fs.readFileSync(path.join(dataDir, "agents.json"), "utf8"));
    const item = manifest.items.find((entry) => entry.label === CHROME_LABEL);
    const info2 = fs.lstatSync(plist);
    if (!item || item.file !== plist || !info2.isFile()) return null;
    const content = fs.readFileSync(plist, "utf8");
    if (sha256(content) !== item.hash) return null;
    if (!content.includes(`--user-data-dir=${path.join(root, "chrome-profile")}`)) return null;
    return plist;
  } catch { return null; }
}

function defaultStopped(fetchImpl = fetch) {
  return async () => {
    try {
      await fetchImpl("http://127.0.0.1:9222/json/version", { signal: AbortSignal.timeout(1500), redirect: "error" });
      return false;
    } catch { return true; }
  };
}

class BrowserRecovery {
  constructor({ storage, userHome, uid = process.getuid?.(), reload = async () => false, log = (message) => console.error(message),
    record = () => {}, now = Date.now, run = launchctl, isStopped = defaultStopped(), sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms)),
    stopWaitMs = 20000 }) {
    this.storage = storage;
    this.userHome = userHome;
    this.uid = uid;
    this.reload = reload;
    this.log = log;
    this.record = record;
    this.now = now;
    this.run = run;
    this.isStopped = isStopped;
    this.sleep = sleep;
    this.stopWaitMs = stopWaitMs;
    this.crashes = [];
    this.busy = false;
    this.stateFile = path.join(storage.data, STATE_FILE);
  }

  /** Called once per crash of the Snapchat tab. The first crash only reloads; a repeat within the window recovers. */
  async onCrash() {
    if (this.busy) return "busy";
    const at = this.now();
    this.crashes = this.crashes.filter((time) => at - time < CRASH_WINDOW_MS);
    this.crashes.push(at);
    if (this.crashes.length === 1) {
      this.log("Snapchat tab crashed; reloading it once.");
      this.busy = true;
      try { await this.reload(); } catch { this.log("Could not reload the crashed tab."); } finally { this.busy = false; }
      return "reloaded";
    }
    return this.recover();
  }

  allowed(at, previous) {
    const attempts = previous?.attempts ?? [];
    if (attempts.some((time) => time > at)) return false;
    if (attempts.length && at - attempts[attempts.length - 1] < MIN_INTERVAL_MS) return false;
    return attempts.filter((time) => at - time < DAY_MS).length < MAX_PER_DAY;
  }

  async recover() {
    this.busy = true;
    const at = this.now();
    const previous = readState(this.stateFile);
    const attempts = (previous?.attempts ?? []).filter((time) => at - time < DAY_MS);
    let code = "ok";
    let moved = 0;
    try {
      if (!this.allowed(at, previous)) {
        code = "rate-limited";
        this.log("Snapchat tab keeps crashing; automatic recovery is paused to avoid a loop.");
        this.save({ status: "failed", code, at, moved: 0, attempts });
        return code;
      }
      attempts.push(at);
      this.log("Snapchat tab crashed again; moving browser caches aside and restarting Chrome.");
      const root = path.dirname(this.storage.home);
      const plist = this.storage.managed && path.basename(this.storage.home) === "helper"
        ? verifyOwnership({ root, dataDir: this.storage.data, userHome: this.userHome }) : null;
      if (!this.storage.managed || path.basename(this.storage.home) !== "helper") code = "not-managed";
      else if (!plist) code = "not-owned";
      if (code === "ok") {
        const target = `gui/${this.uid}/${CHROME_LABEL}`;
        if (!this.run(["bootout", target])) code = "stop-failed";
        if (code === "ok") {
          const deadline = this.now() + this.stopWaitMs;
          while (!(await this.isStopped())) {
            if (this.now() >= deadline) { code = "still-running"; break; }
            await this.sleep(500);
          }
        }
        if (code === "ok") {
          try { moved = moveCaches({ root, now: new Date(at) }); } catch { code = "move-failed"; }
        }
        // Chrome is stopped at this point; start it again even if the move failed so monitoring is not left off.
        if (code !== "stop-failed" && code !== "still-running" && !this.run(["bootstrap", `gui/${this.uid}`, plist])) {
          code = "start-failed";
        }
      }
      this.save({ status: code === "ok" ? "recovered" : "failed", code, at, moved, attempts });
      this.crashes = [];
      this.log(code === "ok" ? `Browser recovery finished; ${moved} cache folder(s) moved to a backup.` : `Browser recovery did not complete (${code}).`);
      return code;
    } catch {
      this.log("Browser recovery stopped unexpectedly.");
      return "move-failed";
    } finally {
      this.busy = false;
    }
  }

  save(state) {
    try { writeState(this.stateFile, { version: 1, ...state, attempts: state.attempts.slice(-10) }); } catch {
      this.log("Could not save the browser recovery result.");
    }
    try {
      this.record({ record_type: "health", observed_at: new Date().toISOString(),
        health: state.status === "recovered" ? "browser-cache-recovered" : "browser-recovery-failed" });
    } catch {}
  }
}

module.exports = { BrowserRecovery, moveCaches, readState, verifyOwnership, CACHE_NAMES, CACHE_PARENTS, STATE_FILE, CODES,
  CRASH_WINDOW_MS, MIN_INTERVAL_MS, MAX_PER_DAY };
