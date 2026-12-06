"use strict";

const fs = require("node:fs");
const net = require("node:net");
const path = require("node:path");
const crypto = require("node:crypto");

const MAX_PATH_BYTES = 100; // macOS limits Unix socket paths to 103 bytes
const MAX_LINE = 2048;

// Both sides call this with the same directory. When the data folder path is too long for a socket,
// a per-user fallback folder is used, and only after checking that this user owns it with mode 0700.
function socketPath(directory) {
  const primary = path.join(directory, "gw.sock");
  if (Buffer.byteLength(primary) <= MAX_PATH_BYTES) return primary;
  const folder = path.join("/tmp", `snapchat-notify-${process.getuid()}`);
  fs.mkdirSync(folder, { recursive: true, mode: 0o700 });
  const stat = fs.lstatSync(folder);
  if (!stat.isDirectory() || stat.isSymbolicLink() || stat.uid !== process.getuid() || (stat.mode & 0o777) !== 0o700) {
    throw new Error("The fallback socket folder is not private.");
  }
  return path.join(folder, `${crypto.createHash("sha256").update(directory).digest("hex").slice(0, 12)}.sock`);
}

// Receiver used by the gateway. Messages are newline-delimited JSON; anything oversized is dropped.
function listen(file, onMessage) {
  try {
    const stat = fs.lstatSync(file);
    if (!stat.isSocket() || stat.uid !== process.getuid()) throw new Error("Refusing to replace a file that is not our socket.");
    fs.unlinkSync(file);
  } catch (error) { if (error.code !== "ENOENT") throw error; }
  const server = net.createServer((socket) => {
    let buffer = "";
    socket.setEncoding("utf8");
    socket.setTimeout(2000, () => socket.destroy());
    socket.on("error", () => socket.destroy());
    socket.on("data", (chunk) => {
      buffer += chunk;
      if (buffer.length > MAX_LINE * 2) { socket.destroy(); return; }
      let index;
      while ((index = buffer.indexOf("\n")) >= 0) {
        const line = buffer.slice(0, index);
        buffer = buffer.slice(index + 1);
        if (line.length > MAX_LINE) continue;
        try { onMessage(JSON.parse(line)); } catch { /* malformed or rejected: ignore */ }
      }
    });
  });
  server.maxConnections = 16;
  return new Promise((resolve, reject) => {
    server.once("error", reject);
    server.listen(file, () => {
      try { fs.chmodSync(file, 0o600); } catch (error) { server.close(); reject(error); return; }
      server.removeListener("error", reject);
      server.on("error", () => {});
      resolve(server);
    });
  });
}

// Fire and forget for the watcher: never throws, never retries, gives up after a short time.
function send(file, message, timeoutMs = 300) {
  return new Promise((resolve) => {
    let done = false;
    const finish = () => { if (!done) { done = true; resolve(); } };
    try {
      const socket = net.createConnection(file);
      socket.setTimeout(timeoutMs, () => { socket.destroy(); finish(); });
      socket.on("error", () => { socket.destroy(); finish(); });
      socket.on("close", finish);
      socket.on("connect", () => socket.end(`${JSON.stringify(message)}\n`));
      socket.unref();
    } catch { finish(); }
  });
}

module.exports = { socketPath, listen, send };
