"use strict";

const fs = require("node:fs");
const path = require("node:path");
const os = require("node:os");
const readline = require("node:readline");
const { loadConfig } = require("./lib");
const { CdpWatcher } = require("./cdp");
const { History, importJsonl, toCsv, publicRecord } = require("./history");
const { Pipeline } = require("./pipeline");
const { manageAgents } = require("./agents");
const { acquireLock, alive } = require("./lock");
const { GapMonitor, readState, statusFromState } = require("./monitor");
const { machineStatus } = require("./status-json");
const { layout } = require("./layout");
const { createPublisher } = require("./remote-publisher");
const { BrowserRecovery } = require("./browser-recovery");
const { remoteCommand, SUBCOMMANDS } = require("./remote-cli");
const { Contacts, discoveryState, startDiscovery, stopDiscovery, observeNotification, targetKey, targetKeys, readDiscoveryDiagnostic } = require("./contacts");

const root = __dirname;
const storage = layout(root, process.env.SNAP_HOME);
const log = path.join(storage.data, "events.jsonl");
const rawLog = path.join(storage.data, "raw.jsonl");
const database = path.join(storage.data, "history.sqlite");
const stateFile = path.join(storage.data, "trigger-state.json");
const lockFile = path.join(storage.data, "watch.lock");
const monitorStateFile = path.join(storage.data, "monitor-state.json");
const contactsFile = path.join(storage.data, "contacts.sqlite");
const discoveryFile = path.join(storage.data, "contacts-discovery.json");
const discoveryDiagnosticFile = path.join(storage.data, "contacts-discovery-diagnostic.json");
const usage = `Usage: node helper/cli.js watch [--discovery] [--raw] | tail [--follow] | export <new-file> | purge-raw | status [--json] | config validate <file> | history list [limit] | history export <json|csv> <new-file> | history import [jsonl-file] | install-agent | uninstall-agent | agent-status | ${SUBCOMMANDS}`;

async function showStatus(machine = false) {
  let running = false;
  try {
    const lock = JSON.parse(fs.readFileSync(lockFile, "utf8"));
    if (!Number.isSafeInteger(lock.pid) || lock.pid < 1) throw new Error("Invalid watcher lock.");
    running = alive(lock.pid);
  } catch (error) {
    if (error.code !== "ENOENT") throw error;
  }
  const config = loadConfig(path.join(storage.home, "config.json"));
  const result = { ...statusFromState(readState(monitorStateFile), running, Date.now(), config.monitor.gapSeconds),
    last_connection_health: null, last_event: null, last_trigger: null };
  try {
    const lines = readline.createInterface({ input: fs.createReadStream(log), crlfDelay: Infinity });
    for await (const line of lines) {
      if (!line.trim()) continue;
      let record;
      try { record = JSON.parse(line); } catch { throw new Error("Local JSONL contains invalid JSON."); }
      if (record.record_type === "health" && ["cdp-connected", "disconnected", "watcher-stopped"].includes(record.health)) {
        result.last_connection_health = { observed_at: record.observed_at, health: record.health };
      }
      if (record.record_type === "event") result.last_event = record;
      if (record.record_type === "trigger") result.last_trigger = record;
    }
  } catch (error) {
    if (error.code !== "ENOENT") throw error;
  }
  result.watcher_lock_present = fs.existsSync(lockFile);
  const safe = { ...machineStatus(result), layout: storage.managed ? "managed" : "legacy checkout" };
  console.log(machine ? JSON.stringify(safe) : JSON.stringify(safe, null, 2));
}

// System errors (ENOENT, EACCES, ...) embed local file paths in their messages.
function publicMessage(error) {
  if (typeof error?.code === "string") return `Operation failed (${error.code}).`;
  return error instanceof Error ? error.message : "Operation failed.";
}

function showTail(follow) {
  function emit(line) {
    if (!line.trim()) return;
    let record;
    try { record = JSON.parse(line); } catch { throw new Error("Local JSONL contains invalid JSON."); }
    console.log(JSON.stringify(publicRecord(record)));
  }
  const initial = fs.readFileSync(log);
  const lines = initial.toString("utf8").trimEnd().split("\n").slice(-50);
  if (initial.length) for (const line of lines) emit(line);
  if (!follow) return;
  let offset = initial.length;
  let pending = "";
  setInterval(() => {
    try {
      const current = fs.statSync(log).size;
      if (current < offset) { offset = 0; pending = ""; }
      if (current === offset) return;
      const fd = fs.openSync(log, "r");
      try {
        const buffer = Buffer.alloc(Math.min(current - offset, 65536));
        const count = fs.readSync(fd, buffer, 0, buffer.length, offset);
        offset += count;
        pending += buffer.subarray(0, count).toString("utf8");
        const lines = pending.split("\n");
        pending = lines.pop();
        if (pending.length > 65536) throw new Error("Local JSONL contains an oversized record.");
        for (const line of lines) emit(line);
      } finally {
        fs.closeSync(fd);
      }
    } catch (error) {
      console.error(`Cannot read local event log: ${publicMessage(error)}`);
      process.exitCode = 1;
      process.exit();
    }
  }, 1000);
}

async function exportEventLog(destination) {
  const fd = fs.openSync(path.resolve(destination), "wx", 0o600);
  try {
    const lines = readline.createInterface({ input: fs.createReadStream(log), crlfDelay: Infinity });
    for await (const line of lines) {
      if (!line.trim()) continue;
      if (line.length > 65536) throw new Error("Local JSONL contains an oversized record.");
      let record;
      try { record = JSON.parse(line); } catch { throw new Error("Local JSONL contains invalid JSON."); }
      fs.writeSync(fd, `${JSON.stringify(publicRecord(record))}\n`);
    }
    fs.fsyncSync(fd);
    fs.closeSync(fd);
  } catch (error) {
    try { fs.closeSync(fd); } catch {}
    try { fs.unlinkSync(path.resolve(destination)); } catch (cleanup) { if (cleanup.code !== "ENOENT") throw cleanup; }
    throw error;
  }
}

async function main(args) {
  const [command, ...rest] = args;
  if (command === "watch") {
    if (rest.some((arg) => !["--discovery", "--raw"].includes(arg))) throw new Error(usage);
    const [major, minor] = process.versions.node.split(".").map(Number);
    if (major < 22 || (major === 22 && minor < 4) || typeof globalThis.WebSocket !== "function") {
      throw new Error("Node.js 22.4 or newer is required.");
    }
    const config = loadConfig(path.join(storage.home, "config.json"));
    const options = { discovery: rest.includes("--discovery"), raw: rest.includes("--raw") };
    if (options.raw) console.error(storage.managed ?
      "WARNING: raw notification titles and bodies will be stored locally in SNAP_HOME/data/raw.jsonl." :
      "WARNING: raw notification titles and bodies will be stored locally in helper/data/raw.jsonl.");
    const release = acquireLock(lockFile);
    let pipeline;
    let monitor;
    try {
      pipeline = new Pipeline({ config, log, rawLog, database, stateFile, remotePublish: createPublisher({ config, dataDir: storage.data }), labelEvent: (record, target) => {
        if (!fs.existsSync(contactsFile)) return;
        const contacts = new Contacts(contactsFile, { busyTimeout: 100 });
        try { contacts.labelEvent(target?.uuid ?? targetKey(config), record); } finally { contacts.close(); }
      } });
      monitor = new GapMonitor({ config: config.monitor, stateFile: monitorStateFile, record: (record) => pipeline.record(record) });
      console.log("Watching loopback Chrome; notification attempts and health are logged locally. Press Ctrl+C to stop.");
      let watcher;
      const recovery = new BrowserRecovery({ storage, userHome: os.homedir(), reload: () => watcher.reloadPage(),
        record: (record) => pipeline.record(record) });
      watcher = new CdpWatcher({ config, options, onCrash: () => { recovery.onCrash().catch(() => {}); }, record: (record, raw = false, sender, target) => pipeline.record(record, raw, sender, target),
        observe: (payload, isTarget = false, target) => {
          try {
            return observeNotification(payload, target?.uuid ?? (Array.isArray(config.targets) ? targetKeys(config) : config.targetUuid),
              contactsFile, discoveryFile, config.history.retentionDays,
              Date.now(), isTarget, discoveryDiagnosticFile, targetKeys(config));
          } catch {
            console.error("Contact discovery is unavailable; no contact was recorded.");
            return true;
          }
        },
        onState: (healthy, reason) => monitor.update(healthy, reason) });
      process.once("SIGINT", () => watcher.stop());
      process.once("SIGTERM", () => watcher.stop());
      let nextContactPrune = 0;
      const timer = setInterval(() => {
        try { monitor.tick(); } catch {
          watcher.failure = new Error("Cannot update local monitoring state.");
          watcher.stop();
        }
        if (Date.now() >= nextContactPrune) {
          nextContactPrune = Date.now() + 3600000;
          try {
            if (fs.existsSync(contactsFile)) {
              const contacts = new Contacts(contactsFile, { busyTimeout: 100 });
              try { contacts.prune(targetKeys(config), Date.now(), config.history.retentionDays); } finally { contacts.close(); }
            }
          } catch { console.error("Contact retention cleanup is unavailable."); }
        }
      }, 5000);
      try { await watcher.run(); } finally {
        clearInterval(timer);
        monitor.stop();
      }
    } finally {
      try {
        if (monitor) await monitor.drain();
        if (pipeline) await pipeline.close();
      } finally { release(); }
    }
  } else if (command === "contacts") {
    const [action, ...args] = rest;
    if (action === "diagnostic" && args.length === 0) {
      const state = discoveryState(discoveryFile);
      const diagnostic = readDiscoveryDiagnostic(discoveryDiagnosticFile, state);
      const config = loadConfig(path.join(storage.home, "config.json"));
      let counts = null;
      try {
        const info = fs.lstatSync(contactsFile);
        if (!info.isFile() || info.isSymbolicLink()) throw new Error("Invalid contacts database.");
        const { DatabaseSync } = require("node:sqlite");
        const db = new DatabaseSync(contactsFile, { readOnly: true });
        try {
          db.exec("PRAGMA busy_timeout=1000");
          counts = {
            contacts: db.prepare("SELECT count(*) AS count FROM contacts").get().count,
            observations: db.prepare("SELECT count(*) AS count FROM observations").get().count,
            current_target: targetKeys(config).reduce((count, key) =>
              count + db.prepare("SELECT count(*) AS count FROM contacts WHERE candidate=?").get(key).count, 0)
          };
        } finally { db.close(); }
      } catch (error) {
        if (error.code !== "ENOENT") throw error;
      }
      console.log(JSON.stringify({ discovery_active: Boolean(state), ...diagnostic, counts }, null, 2));
    } else if (action === "state" && args.length === 0) {
      const state = discoveryState(discoveryFile);
      console.log(JSON.stringify({ active: Boolean(state), expires: state?.expires ?? null }));
    } else if (action === "start" && args.length === 1 && ["10", "60", "1440"].includes(args[0])) {
      startDiscovery(discoveryFile, Number(args[0]) * 60000);
      console.log(JSON.stringify({ ok: true }));
    } else if (action === "stop" && args.length === 0) {
      stopDiscovery(discoveryFile);
      console.log(JSON.stringify({ ok: true }));
    } else if (["list", "rename", "nickname-current", "forget", "forget-all", "pin"].includes(action)) {
      let input = {};
      if (["rename", "nickname-current", "forget", "pin"].includes(action)) {
        let text = "";
        for await (const chunk of process.stdin) {
          text += chunk;
          if (text.length > 4096) throw new Error("Invalid contacts request.");
        }
        input = JSON.parse(text);
      }
      if (args.length) throw new Error("Invalid contacts request.");
      const config = loadConfig(path.join(storage.home, "config.json"));
      const contacts = new Contacts(contactsFile);
      try {
        if (action === "list") {
          const state = discoveryState(discoveryFile);
          console.log(JSON.stringify({ contacts: contacts.list(targetKeys(config), Date.now(), config.history.retentionDays),
            discovery: { active: Boolean(state), expires: state?.expires ?? null } }));
        }
        else {
          if (action === "rename") contacts.rename(input.handle, input.name);
          if (action === "nickname-current") {
            const keys = targetKeys(config);
            if (keys.length !== 1) throw new Error("Choose a person to rename.");
            contacts.nicknameCurrent(keys[0], input.name);
          }
          if (action === "forget") contacts.forget(input.handle);
          if (action === "pin") contacts.pin(input.handle);
          if (action === "forget-all") contacts.forgetAll();
          console.log(JSON.stringify({ ok: true }));
        }
      } finally { contacts.close(); }
    } else throw new Error("Invalid contacts request.");
  } else if (command === "tail" && (rest.length === 0 || (rest.length === 1 && rest[0] === "--follow"))) {
    showTail(rest.length === 1);
  } else if (command === "export" && rest.length === 1) {
    await exportEventLog(rest[0]);
    console.log("Exported local event log.");
  } else if (command === "purge-raw" && rest.length === 0) {
    try {
      fs.unlinkSync(rawLog);
      console.log("Deleted the local raw notification log.");
    } catch (error) {
      if (error.code === "ENOENT") console.log("No local raw notification log exists.");
      else throw error;
    }
  } else if (command === "status" && (rest.length === 0 || (rest.length === 1 && rest[0] === "--json"))) {
    await showStatus(rest.length === 1);
  } else if (command === "config" && rest.length === 2 && rest[0] === "validate") {
    try {
      loadConfig(rest[1]);
      console.log(JSON.stringify({ valid: true }));
    } catch (error) {
      const labels = ["root configuration", "history configuration", "trigger configuration",
        "monitor configuration", "monitor.alerts configuration", "targets configuration", "target configuration",
        "target uuid", "target displayName", "target confirmed", "target enabled", "targetUuid", "targetName", "confirmedTargetUuid",
        "history.targetOnly", "history.eventTypes", "history.retentionDays", "history.jsonlAll",
        "trigger.enabled", "trigger.dryRun", "trigger.eventTypes", "trigger.cooldownSeconds", "trigger.timeoutSeconds",
        "trigger.shortcut", "trigger.script", "trigger.shortcutInputFields", "trigger.actions", "monitor.gapSeconds", "monitor.alerts.enabled", "monitor.alerts.dryRun",
        "monitor.alerts.cooldownSeconds", "monitor.alerts.timeoutSeconds"];
      const allowed = new Set(labels.flatMap((label) => [`Invalid ${label}.`, `${label} must be a boolean.`]));
      for (const message of ["Cannot parse helper/config.json; expected JSON.",
        "Set a valid targetUuid or targetName in helper/config.json.",
        "trigger.script must be an absolute path.",
        "Enabling triggers requires matching targetUuid and confirmedTargetUuid, and a shortcut or script."]) allowed.add(message);
      const reason = allowed.has(error.message) ? error.message : "Configuration is invalid or unreadable.";
      console.log(JSON.stringify({ valid: false, error: "Configuration is invalid or unreadable.", reason }));
      process.exitCode = 1;
    }
  } else if (["install-agent", "uninstall-agent", "agent-status"].includes(command) && rest.length === 0) {
    if (command === "install-agent") loadConfig(path.join(storage.home, "config.json"));
    const operation = { "install-agent": "install", "uninstall-agent": "uninstall", "agent-status": "status" }[command];
    manageAgents(operation, { home: os.homedir(), repo: path.dirname(root), node: process.execPath,
      uid: process.getuid(), dataHome: storage.managed ? storage.home : undefined });
  } else if (command === "remote") {
    await remoteCommand(rest, { storage, codeRoot: root });
  } else if (command === "history") {
    const [action, ...args] = rest;
    const config = loadConfig(path.join(storage.home, "config.json"));
    const history = new History(database, config.history.retentionDays);
    try {
      if (action === "list" && args.length <= 1 && (!args.length || /^[1-9]\d{0,3}$/.test(args[0]))) {
        console.log(JSON.stringify(history.list(args.length ? Number(args[0]) : 100).map(publicRecord), null, 2));
      } else if (action === "export" && args.length === 2 && ["json", "csv"].includes(args[0])) {
        const records = history.list(-1).map(publicRecord);
        const content = args[0] === "json" ? `${JSON.stringify(records, null, 2)}\n` : toCsv(records);
        fs.writeFileSync(path.resolve(args[1]), content, { flag: "wx", mode: 0o600 });
        console.log("Exported SQLite history.");
      } else if (action === "import" && args.length <= 1) {
        const result = await importJsonl(history, args.length ? path.resolve(args[0]) : log, config);
        console.log(`Imported ${result.inserted} records; skipped ${result.skipped} filtered, duplicate, or expired records.`);
      } else throw new Error(usage);
    } finally { history.close(); }
  } else {
    throw new Error(usage);
  }
}

main(process.argv.slice(2)).catch((error) => {
  console.error(process.argv[2] === "contacts" ? "Contacts operation failed." : publicMessage(error));
  process.exitCode = 1;
});
