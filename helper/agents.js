"use strict";

const fs = require("node:fs");
const path = require("node:path");
const crypto = require("node:crypto");
const { spawnSync } = require("node:child_process");

const LABELS = ["com.snapchat-notify.chrome", "com.snapchat-notify.watcher"];
const CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome";
const hash = (value) => crypto.createHash("sha256").update(value).digest("hex");
const xml = (value) => String(value).replace(/&/g, "&amp;").replace(/</g, "&lt;")
  .replace(/>/g, "&gt;").replace(/"/g, "&quot;").replace(/'/g, "&apos;");

function plist(label, args, home, cwd, dataHome, runtimeHash) {
  const array = args.map((arg) => `      <string>${xml(arg)}</string>`).join("\n");
  return `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
  <dict>
    <key>Label</key><string>${xml(label)}</string>
    <key>ProgramArguments</key><array>
${array}
    </array>
    <key>WorkingDirectory</key><string>${xml(cwd)}</string>
    <key>EnvironmentVariables</key><dict>
      <key>HOME</key><string>${xml(home)}</string>
      <key>PATH</key><string>/usr/bin:/bin:/usr/sbin:/sbin</string>
${dataHome ? `      <key>SNAP_HOME</key><string>${xml(dataHome)}</string>\n` : ""}\
${runtimeHash ? `      <key>SNAP_RUNTIME_SHA256</key><string>${xml(runtimeHash)}</string>\n` : ""}\
    </dict>
    <key>RunAtLoad</key><true/>
    <key>KeepAlive</key><true/>
    <key>ThrottleInterval</key><integer>30</integer>
    <key>StandardOutPath</key><string>/dev/null</string>
    <key>StandardErrorPath</key><string>/dev/null</string>
  </dict>
</plist>
`;
}

function definitions({ home, repo, node, chrome = CHROME, dataHome, profileVersion = "legacy", runtimeHash }) {
  const runner = path.join(repo, "helper", "agent-runner.js");
  if (dataHome !== undefined && !path.isAbsolute(dataHome)) throw new Error("Invalid managed data directory.");
  const managedRoot = path.join(home, "Library", "Application Support", "SnapchatNotify");
  if (!["legacy", "managed"].includes(profileVersion) ||
      (profileVersion === "managed" && (dataHome !== path.join(managedRoot, "helper") ||
       repo !== path.join(managedRoot, "runtime") || node !== path.join(repo, "node") || chrome !== CHROME ||
       typeof runtimeHash !== "string" || !/^[0-9a-f]{64}$/.test(runtimeHash))) ||
      (profileVersion === "legacy" && runtimeHash !== undefined)) {
    throw new Error("Invalid Chrome profile version or managed installation paths.");
  }
  const profile = profileVersion === "managed" ? path.join(managedRoot, "chrome-profile") : path.join(home, "SnapChrome");
  const firstRunFlags = profileVersion === "managed" ? ["--no-first-run", "--no-default-browser-check"] : [];
  const directory = path.join(dataHome || path.join(repo, "helper"), "data", "agent-logs");
  return [
    { label: LABELS[0], content: plist(LABELS[0], [node, runner, path.join(directory, "chrome"),
      "quiet", chrome, "--remote-debugging-address=127.0.0.1", "--remote-debugging-port=9222",
      `--user-data-dir=${profile}`, ...firstRunFlags, "https://www.snapchat.com/web"], home, repo, dataHome, runtimeHash) },
    { label: LABELS[1], content: plist(LABELS[1], [node, runner, path.join(directory, "watcher"),
      "capture", node, path.join(repo, "helper", "cli.js"), "watch", "--discovery"], home, repo, dataHome, runtimeHash) }
  ].map((item) => ({ ...item, file: path.join(home, "Library", "LaunchAgents", `${item.label}.plist`) }));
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

function manageAgents(operation, { home, repo, node, uid, chrome = CHROME, dataHome, run = command, print = console.log }) {
  const domain = `gui/${uid}`;
  if (!run(["print", domain])) throw new Error(`No accessible ${domain} GUI session. Log in to macOS first.`);
  const items = definitions({ home, repo, node, chrome, dataHome });
  const manifestFile = path.join(dataHome || path.join(repo, "helper"), "data", "agents.json");
  const manifest = { version: 1, items: items.map(({ label, file, content }) => ({ label, file, hash: hash(content) })) };
  let saved;
  try { saved = JSON.parse(readRegular(manifestFile)); } catch (error) {
    if (error.code !== "ENOENT") throw new Error("Cannot read the agent ownership manifest; refusing to change agents.");
  }
  if (saved && (saved.version !== 1 || !Array.isArray(saved.items) || saved.items.length !== items.length ||
      saved.items.some((entry, index) => entry.label !== items[index].label || entry.file !== items[index].file ||
        typeof entry.hash !== "string" || !/^[0-9a-f]{64}$/.test(entry.hash)))) {
    throw new Error("Invalid agent ownership manifest; refusing to change agents.");
  }
  if (operation === "install" && saved && JSON.stringify(saved) !== JSON.stringify(manifest)) {
    throw new Error("Agent definitions changed; uninstall them before reinstalling with this Node path.");
  }
  if (operation === "status") {
    for (const item of items) print(`${item.label}: ${run(["print", `${domain}/${item.label}`]) ? "loaded" : "not loaded"}`);
    return;
  }
  if (!["install", "uninstall"].includes(operation)) throw new Error("Invalid agent operation.");
  for (const [index, item] of items.entries()) {
    if (fs.existsSync(item.file)) {
      if (!saved || hash(readRegular(item.file)) !== saved.items[index].hash) {
        throw new Error(`Agent file is not owned by this checkout or has changed: ${item.file}`);
      }
    } else if (!saved && run(["print", `${domain}/${item.label}`])) {
      throw new Error(`Agent label already exists and is not owned by this checkout: ${item.label}`);
    }
  }
  if (operation === "install") {
    fs.accessSync(node, fs.constants.X_OK);
    fs.accessSync(chrome, fs.constants.X_OK);
    print(`Install and load user agents in ${domain}: ${items.map((item) => item.file).join(", ")}`);
    print(`Chrome: ${chrome}; Node: ${node}; checkout: ${repo}; local logs: helper/data/agent-logs`);
    fs.mkdirSync(path.dirname(manifestFile), { recursive: true, mode: 0o700 });
    fs.mkdirSync(path.dirname(items[0].file), { recursive: true, mode: 0o700 });
    if (!saved) fs.writeFileSync(manifestFile, JSON.stringify(manifest, null, 2), { flag: "wx", mode: 0o600 });
    for (const item of items) {
      if (!fs.existsSync(item.file)) fs.writeFileSync(item.file, item.content, { flag: "wx", mode: 0o600 });
      if (!run(["print", `${domain}/${item.label}`]) && !run(["bootstrap", domain, item.file])) {
        throw new Error(`Could not load ${item.label}. Rerun install-agent or uninstall-agent.`);
      }
    }
  } else {
    if (!saved) {
      print("No agents owned by this checkout are installed.");
      return;
    }
    print(`Unload and remove user agents in ${domain}; Chrome will close. Local data and logs remain.`);
    for (const item of [...items].reverse()) {
      if (run(["print", `${domain}/${item.label}`]) && !run(["bootout", `${domain}/${item.label}`])) {
        throw new Error(`Could not unload ${item.label}; no ownership record was removed.`);
      }
      if (fs.existsSync(item.file)) {
        const expected = saved.items.find((entry) => entry.label === item.label);
        if (hash(readRegular(item.file)) !== expected.hash) throw new Error(`Agent file changed: ${item.file}`);
        fs.unlinkSync(item.file);
      }
    }
    fs.unlinkSync(manifestFile);
  }
}

module.exports = { CHROME, LABELS, plist, definitions, manageAgents };
