"use strict";

const fs = require("node:fs");
const path = require("node:path");
const { spawn } = require("node:child_process");

const LIMIT = 512 * 1024;
const [prefix, mode, program, ...args] = process.argv.slice(2);
if (!path.isAbsolute(prefix || "") || !["quiet", "capture"].includes(mode) || !path.isAbsolute(program || "")) {
  throw new Error("Invalid LaunchAgent runner arguments.");
}
fs.mkdirSync(path.dirname(prefix), { recursive: true, mode: 0o700 });
const filename = `${prefix}.log`;

function log(data) {
  let buffer = Buffer.isBuffer(data) ? data : Buffer.from(data);
  if (buffer.length > LIMIT) buffer = buffer.subarray(buffer.length - LIMIT);
  let size = 0;
  try { size = fs.statSync(filename).size; } catch (error) { if (error.code !== "ENOENT") throw error; }
  if (size + buffer.length > LIMIT) {
    try { fs.renameSync(filename, `${filename}.1`); } catch (error) { if (error.code !== "ENOENT") throw error; }
  }
  const fd = fs.openSync(filename, "a", 0o600);
  try { fs.fchmodSync(fd, 0o600); fs.writeSync(fd, buffer); } finally { fs.closeSync(fd); }
}

log(`${new Date().toISOString()} agent process starting\n`);
const child = spawn(program, args, { shell: false, stdio: ["ignore", mode === "capture" ? "pipe" : "ignore", mode === "capture" ? "pipe" : "ignore"] });
if (mode === "capture") {
  child.stdout.on("data", log);
  child.stderr.on("data", log);
}
for (const signal of ["SIGTERM", "SIGINT"]) process.on(signal, () => child.kill(signal));
child.on("error", () => { log(`${new Date().toISOString()} agent process failed to start\n`); process.exitCode = 1; });
child.on("exit", (code, signal) => {
  log(`${new Date().toISOString()} agent process exited (${signal || code})\n`);
  process.exitCode = code === 0 ? 0 : 1;
});
