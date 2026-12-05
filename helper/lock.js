"use strict";

const fs = require("node:fs");
const path = require("node:path");
const crypto = require("node:crypto");

function alive(pid) {
  try { process.kill(pid, 0); return true; } catch (error) {
    if (error.code === "ESRCH") return false;
    if (error.code === "EPERM") return true;
    throw error;
  }
}

function acquireLock(file, isAlive = alive) {
  fs.mkdirSync(path.dirname(file), { recursive: true, mode: 0o700 });
  const reclaim = `${file}.reclaim`;
  let guard;
  try { guard = fs.openSync(reclaim, "wx", 0o600); } catch (error) {
    if (error.code === "EEXIST") throw new Error("Watcher lock recovery is in progress or its reclaim file is stale.");
    throw error;
  }
  const token = crypto.randomUUID();
  try {
    try {
      const stat = fs.lstatSync(file);
      if (!stat.isFile() || stat.isSymbolicLink()) throw new Error("Watcher lock is not a regular file.");
      const old = JSON.parse(fs.readFileSync(file, "utf8"));
      if (!Number.isSafeInteger(old.pid) || old.pid < 1 || typeof old.token !== "string" ||
          !/^[0-9a-f-]{36}$/i.test(old.token)) throw new Error("Watcher lock is invalid.");
      if (isAlive(old.pid)) throw new Error("A watcher lock exists for a running process.");
      const current = fs.lstatSync(file);
      if (current.ino !== stat.ino || current.dev !== stat.dev) throw new Error("Watcher lock changed during recovery.");
      fs.unlinkSync(file);
    } catch (error) {
      if (error.code !== "ENOENT") throw error;
    }
    const fd = fs.openSync(file, "wx", 0o600);
    try { fs.writeFileSync(fd, JSON.stringify({ pid: process.pid, token })); } catch (error) {
      fs.closeSync(fd);
      fs.unlinkSync(file);
      throw error;
    }
    fs.closeSync(fd);
  } finally {
    fs.closeSync(guard);
    fs.unlinkSync(reclaim);
  }
  return () => {
    const contents = JSON.parse(fs.readFileSync(file, "utf8"));
    if (contents.token !== token) throw new Error("Watcher lock changed unexpectedly; not removing it.");
    fs.unlinkSync(file);
  };
}

module.exports = { acquireLock, alive };
