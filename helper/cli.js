"use strict";

const fs = require("node:fs");
const path = require("node:path");
const { constants } = require("node:fs");
const { loadConfig, appendJsonl } = require("./lib");
const { CdpWatcher } = require("./cdp");

const root = __dirname;
const log = path.join(root, "data", "events.jsonl");
const rawLog = path.join(root, "data", "raw.jsonl");
const usage = "Usage: node helper/cli.js watch [--discovery] [--raw] | tail [--follow] | export <new-file> | purge-raw";

function showTail(follow) {
  const initial = fs.readFileSync(log);
  const lines = initial.toString("utf8").trimEnd().split("\n").slice(-50);
  if (initial.length) console.log(lines.join("\n"));
  if (!follow) return;
  let offset = initial.length;
  setInterval(() => {
    try {
      const current = fs.statSync(log).size;
      if (current < offset) offset = 0;
      if (current === offset) return;
      const fd = fs.openSync(log, "r");
      try {
        const buffer = Buffer.alloc(Math.min(current - offset, 65536));
        const count = fs.readSync(fd, buffer, 0, buffer.length, offset);
        offset += count;
        process.stdout.write(buffer.subarray(0, count));
      } finally {
        fs.closeSync(fd);
      }
    } catch (error) {
      console.error(`Cannot read local event log: ${error.message}`);
      process.exitCode = 1;
      process.exit();
    }
  }, 1000);
}

async function main(args) {
  const [command, ...rest] = args;
  if (command === "watch") {
    if (rest.some((arg) => !["--discovery", "--raw"].includes(arg))) throw new Error(usage);
    const [major, minor] = process.versions.node.split(".").map(Number);
    if (major < 22 || (major === 22 && minor < 4) || typeof globalThis.WebSocket !== "function") {
      throw new Error("Node.js 22.4 or newer is required.");
    }
    const config = loadConfig(path.join(root, "config.json"));
    const options = { discovery: rest.includes("--discovery"), raw: rest.includes("--raw") };
    if (options.raw) console.error("WARNING: raw notification titles and bodies will be stored locally in helper/data/raw.jsonl.");
    console.log("Watching loopback Chrome; notification attempts and health are logged locally. Press Ctrl+C to stop.");
    const watcher = new CdpWatcher({
      config, options,
      record: (record, raw = false) => appendJsonl(raw ? rawLog : log, record)
    });
    process.once("SIGINT", () => watcher.stop());
    process.once("SIGTERM", () => watcher.stop());
    await watcher.run();
  } else if (command === "tail" && (rest.length === 0 || (rest.length === 1 && rest[0] === "--follow"))) {
    showTail(rest.length === 1);
  } else if (command === "export" && rest.length === 1) {
    fs.copyFileSync(log, path.resolve(rest[0]), constants.COPYFILE_EXCL);
    console.log("Exported local event log.");
  } else if (command === "purge-raw" && rest.length === 0) {
    try {
      fs.unlinkSync(rawLog);
      console.log("Deleted the local raw notification log.");
    } catch (error) {
      if (error.code === "ENOENT") console.log("No local raw notification log exists.");
      else throw error;
    }
  } else {
    throw new Error(usage);
  }
}

main(process.argv.slice(2)).catch((error) => {
  console.error(error.message);
  process.exitCode = 1;
});
