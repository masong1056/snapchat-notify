"use strict";

const fs = require("node:fs");
const path = require("node:path");
const crypto = require("node:crypto");
const { spawnSync } = require("node:child_process");
const { plist } = require("./agents");

// The gateway has its own launchd label and ownership record. It is deliberately NOT part of
// helper/agents.js: that manifest requires exactly two items, so adding a third there would
// make every existing installation report "Invalid agent ownership manifest".
const LABEL = "com.snapchat-notify.remote";
const hash = (value) => crypto.createHash("sha256").update(value).digest("hex");

function definition({ home, repo, node, dataHome, runtimeHash }) {
  if (!path.isAbsolute(repo) || !path.isAbsolute(node)) throw new Error("Invalid gateway agent paths.");
  if (dataHome !== undefined && !path.isAbsolute(dataHome)) throw new Error("Invalid managed data directory.");
  const managedRoot = path.join(home, "Library", "Application Support", "SnapchatNotify");
  // A runtime hash means the app-managed layout, which has exact required paths.
  if (runtimeHash !== undefined && (typeof runtimeHash !== "string" || !/^[0-9a-f]{64}$/.test(runtimeHash) ||
      dataHome !== path.join(managedRoot, "helper") || repo !== path.join(managedRoot, "runtime") || node !== path.join(repo, "node"))) {
    throw new Error("Invalid managed installation paths.");
  }
  const logs = path.join(dataHome || path.join(repo, "helper"), "data", "agent-logs");
  const content = plist(LABEL, [node, path.join(repo, "helper", "agent-runner.js"), path.join(logs, "remote"), "capture", node,
    path.join(repo, "helper", "cli.js"), "remote", "serve"], home, repo, dataHome, runtimeHash);
  return { label: LABEL, content, file: path.join(home, "Library", "LaunchAgents", `${LABEL}.plist`) };
}

function command(args) {
  const result = spawnSync("/bin/launchctl", args, { stdio: "ignore" });
  if (result.error) throw result.error;
  return result.status === 0;
}

function readRegular(filename) {
  const stat = fs.lstatSync(filename);
  if (!stat.isFile() || stat.isSymbolicLink()) throw new Error(`Not a regular agent file: ${filename}`);
  return fs.readFileSync(filename, "utf8");
}

function manageRemoteAgent(operation, { home, repo, node, uid, dataHome, runtimeHash, run = command, print = console.log }) {
  const domain = `gui/${uid}`;
  if (!run(["print", domain])) throw new Error(`No accessible ${domain} GUI session. Log in to macOS first.`);
  const item = definition({ home, repo, node, dataHome, runtimeHash });
  const manifestFile = path.join(dataHome || path.join(repo, "helper"), "data", "remote-agent.json");
  const manifest = { version: 1, label: item.label, file: item.file, hash: hash(item.content) };
  let saved;
  try { saved = JSON.parse(readRegular(manifestFile)); } catch (error) {
    if (error.code !== "ENOENT") throw new Error("Cannot read the gateway agent ownership record; refusing to change it.");
  }
  if (saved && (saved.version !== 1 || saved.label !== item.label || saved.file !== item.file ||
      typeof saved.hash !== "string" || !/^[0-9a-f]{64}$/.test(saved.hash))) {
    throw new Error("Invalid gateway agent ownership record; refusing to change it.");
  }
  if (operation === "status") {
    print(`${item.label}: ${run(["print", `${domain}/${item.label}`]) ? "loaded" : "not loaded"}`);
    return;
  }
  if (!["install", "uninstall"].includes(operation)) throw new Error("Invalid agent operation.");
  if (operation === "install" && saved && saved.hash !== manifest.hash) {
    throw new Error("The gateway agent definition changed; uninstall it before reinstalling with this Node path.");
  }
  if (fs.existsSync(item.file)) {
    if (!saved || hash(readRegular(item.file)) !== saved.hash) throw new Error(`Agent file is not owned by this checkout or has changed: ${item.file}`);
  } else if (!saved && run(["print", `${domain}/${item.label}`])) {
    throw new Error(`Agent label already exists and is not owned by this checkout: ${item.label}`);
  }
  if (operation === "install") {
    fs.accessSync(node, fs.constants.X_OK);
    print(`Install and load the Remote gateway agent in ${domain}: ${item.file}`);
    print("It only listens on your Tailscale address, and only after you run: remote enable");
    fs.mkdirSync(path.dirname(manifestFile), { recursive: true, mode: 0o700 });
    fs.mkdirSync(path.dirname(item.file), { recursive: true, mode: 0o700 });
    if (!saved) fs.writeFileSync(manifestFile, JSON.stringify(manifest, null, 2), { flag: "wx", mode: 0o600 });
    if (!fs.existsSync(item.file)) fs.writeFileSync(item.file, item.content, { flag: "wx", mode: 0o600 });
    if (!run(["print", `${domain}/${item.label}`]) && !run(["bootstrap", domain, item.file])) {
      throw new Error(`Could not load ${item.label}. Rerun remote install-agent or remote uninstall-agent.`);
    }
  } else {
    if (!saved) { print("No Remote gateway agent owned by this checkout is installed."); return; }
    print(`Unload and remove the Remote gateway agent in ${domain}. Paired devices and data remain.`);
    if (run(["print", `${domain}/${item.label}`]) && !run(["bootout", `${domain}/${item.label}`])) {
      throw new Error(`Could not unload ${item.label}; no ownership record was removed.`);
    }
    if (fs.existsSync(item.file)) fs.unlinkSync(item.file);
    fs.unlinkSync(manifestFile);
  }
}

module.exports = { LABEL, definition, manageRemoteAgent };
