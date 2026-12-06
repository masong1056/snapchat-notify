"use strict";

const fs = require("node:fs");
const path = require("node:path");
const crypto = require("node:crypto");
const { createServerIdentity, fingerprintOfPem } = require("./remote-cert");
const { DEFAULT_PORT, FORWARDABLE, LIMITS, generateCode } = require("./remote-protocol");

const hex = (value, size) => typeof value === "string" && new RegExp(`^[0-9a-f]{${size}}$`).test(value);
const FILE_LIMIT = 256 * 1024;

// Printable text only: no control or bidirectional-override characters, so it is safe to show in a terminal.
function cleanText(value, max) {
  if (typeof value !== "string") return null;
  const result = value.trim().normalize("NFC");
  return result && result.length <= max && !/[\u0000-\u001f\u007f-\u009f\u202a-\u202e\u2066-\u2069]/u.test(result) ? result : null;
}

// The nickname the owner typed for a person, made safe to send: no control or direction characters, and at most
// 64 characters AND 64 bytes (the client rejects longer text), cut on a character boundary. Null when unusable.
function wireNickname(value) {
  if (typeof value !== "string") return null;
  const text = value.trim().normalize("NFC");
  if (!text || /[\u0000-\u001f\u007f-\u009f\u202a-\u202e\u2066-\u2069]/u.test(text)) return null;
  let result = "";
  for (const char of text) {
    if (result.length + char.length > 64 || Buffer.byteLength(result + char) > 64) break;
    result += char;
  }
  return result.trim() || null;
}

class RemoteStore {
  constructor(directory) {
    this.dir = directory;
    this.cache = new Map();
  }

  ensure() {
    fs.mkdirSync(this.dir, { recursive: true, mode: 0o700 });
    fs.chmodSync(this.dir, 0o700);
    fs.mkdirSync(path.join(this.dir, "pending"), { recursive: true, mode: 0o700 });
  }

  file(name) { return path.join(this.dir, name); }

  readText(file) {
    const stat = fs.lstatSync(file);
    if (!stat.isFile() || stat.isSymbolicLink() || stat.size > FILE_LIMIT) throw new Error("Not a regular remote file.");
    return fs.readFileSync(file, "utf8");
  }

  readJson(name, fallback) {
    try { return JSON.parse(this.readText(this.file(name))); } catch (error) {
      if (error.code === "ENOENT") return fallback;
      throw new Error("Cannot read a remote data file.");
    }
  }

  writeJson(name, value, { exclusive = false } = {}) {
    this.ensure();
    const target = this.file(name);
    const temporary = `${target}.${process.pid}.${crypto.randomBytes(4).toString("hex")}.tmp`;
    fs.writeFileSync(temporary, `${JSON.stringify(value)}\n`, { flag: "wx", mode: 0o600 });
    try {
      if (exclusive && fs.existsSync(target)) throw new Error("File exists.");
      fs.renameSync(temporary, target);
    } catch (error) {
      try { fs.unlinkSync(temporary); } catch { /* already gone */ }
      throw error;
    }
  }

  // Re-reads only when the file changed, so per-request checks stay cheap.
  cached(name, parse) {
    const file = this.file(name);
    let stat;
    try { stat = fs.lstatSync(file); } catch (error) {
      if (error.code === "ENOENT") return parse(undefined);
      throw error;
    }
    const stamp = `${stat.ino}:${stat.mtimeMs}:${stat.size}`;
    const hit = this.cache.get(name);
    if (hit && hit.stamp === stamp) return hit.value;
    const value = parse(this.readJson(name, undefined));
    this.cache.set(name, { stamp, value });
    return value;
  }

  state() {
    return this.cached("state.json", (raw) => {
      if (raw === undefined) return { version: 1, enabled: false, port: DEFAULT_PORT, eventTypes: [...FORWARDABLE], salt: null, labels: {} };
      const labels = raw.labels && typeof raw.labels === "object" && !Array.isArray(raw.labels) ? raw.labels : {};
      if (!raw || raw.version !== 1 || typeof raw.enabled !== "boolean" || !Number.isInteger(raw.port) || raw.port < 1024 || raw.port > 65535 ||
          !Array.isArray(raw.eventTypes) || raw.eventTypes.some((type) => !FORWARDABLE.includes(type)) ||
          (raw.salt !== null && !hex(raw.salt, 64)) ||
          Object.entries(labels).some(([id, label]) => !hex(id, 32) || cleanText(label, 64) === null)) {
        throw new Error("Invalid remote state.");
      }
      return { version: 1, enabled: raw.enabled, port: raw.port, eventTypes: [...new Set(raw.eventTypes)], salt: raw.salt, labels: { ...labels } };
    });
  }

  saveState(state) {
    this.writeJson("state.json", state);
  }

  // Missing or unreadable state means "off": a damaged file must never turn the gateway on.
  stateOrOff() {
    try { return this.state(); } catch { return { version: 1, enabled: false, port: DEFAULT_PORT, eventTypes: [], salt: null, labels: {} }; }
  }

  enable(port) {
    this.ensure();
    const state = this.state();
    const next = { ...state, enabled: true, port: port ?? state.port, salt: state.salt ?? crypto.randomBytes(32).toString("hex") };
    this.ensureIdentity();
    this.saveState(next);
    return next;
  }

  disable() {
    this.ensure();
    this.saveState({ ...this.state(), enabled: false });
    this.clearPairing();
  }

  setLabel(id, label) {
    const state = this.state();
    if (!hex(id, 32)) throw new Error("Invalid target id.");
    const labels = { ...state.labels };
    if (label === null) delete labels[id];
    else {
      const text = cleanText(label, 64);
      if (text === null) throw new Error("Invalid label.");
      if (!(id in labels) && Object.keys(labels).length >= 20) throw new Error("Too many labels.");
      labels[id] = text;
    }
    this.saveState({ ...state, labels });
  }

  targetId(uuid) {
    const { salt } = this.state();
    if (!salt) throw new Error("Remote is not set up.");
    return crypto.createHmac("sha256", Buffer.from(salt, "hex")).update(`target|${String(uuid).toLowerCase()}`).digest("hex").slice(0, 32);
  }

  ensureIdentity() {
    this.ensure();
    const key = this.file("server-key.pem");
    const cert = this.file("server-cert.pem");
    const haveKey = fs.existsSync(key);
    const haveCert = fs.existsSync(cert);
    if (haveKey !== haveCert) throw new Error("The server identity is incomplete; remove the remote data folder to start over.");
    if (haveKey) return;
    const identity = createServerIdentity();
    fs.writeFileSync(key, identity.keyPem, { flag: "wx", mode: 0o600 });
    fs.writeFileSync(cert, identity.certPem, { flag: "wx", mode: 0o600 });
  }

  identity() {
    try {
      const keyPem = this.readText(this.file("server-key.pem"));
      const certPem = this.readText(this.file("server-cert.pem"));
      return { keyPem, certPem, fingerprint: fingerprintOfPem(certPem) };
    } catch { return null; }
  }

  devices() {
    return this.cached("devices.json", (raw) => {
      if (raw === undefined) return [];
      if (!raw || raw.version !== 1 || !Array.isArray(raw.devices) || raw.devices.length > LIMITS.devices) throw new Error("Invalid devices file.");
      return raw.devices.map((device) => {
        if (!hex(device.id, 32) || typeof device.publicKey !== "string" || cleanText(device.nickname, 64) === null ||
            cleanText(device.hostname, 128) === null || cleanText(device.os, 32) === null) throw new Error("Invalid devices file.");
        return device;
      });
    });
  }

  devicesOrEmpty() {
    try { return this.devices(); } catch { return []; }
  }

  findDevice(id) { return this.devicesOrEmpty().find((device) => device.id === id) ?? null; }

  saveDevices(devices) { this.writeJson("devices.json", { version: 1, devices }); }

  addDevice(device) {
    const devices = this.devices();
    if (devices.length >= LIMITS.devices) throw new Error("Too many paired devices.");
    if (devices.some((item) => item.publicKey === device.publicKey)) throw new Error("This device key is already paired.");
    this.saveDevices([...devices, device]);
  }

  // Accepts a full id or a unique prefix of at least 4 characters.
  removeDevice(idOrPrefix) {
    const devices = this.devices();
    const matches = typeof idOrPrefix === "string" && idOrPrefix.length >= 4 ? devices.filter((device) => device.id.startsWith(idOrPrefix)) : [];
    if (matches.length !== 1) throw new Error(matches.length > 1 ? "That id matches more than one device." : "No such device.");
    this.saveDevices(devices.filter((device) => device !== matches[0]));
    return matches[0];
  }

  seen() { try { return this.readJson("seen.json", {}); } catch { return {}; } }
  saveSeen(value) { this.writeJson("seen.json", value); }

  startPairing(now = Date.now()) {
    this.ensure();
    const current = this.pairing(now);
    if (current) throw new Error("A pairing code is already active. Wait for it to expire or cancel it first.");
    const session = { id: crypto.randomBytes(8).toString("hex"), code: generateCode(), expiresAt: now + LIMITS.pairSeconds * 1000 };
    this.writeJson("pairing.json", session);
    return session;
  }

  pairing(now = Date.now()) {
    let session;
    try { session = this.readJson("pairing.json", undefined); } catch { return null; }
    if (!session || !hex(session.id, 16) || typeof session.code !== "string" || !Number.isFinite(session.expiresAt)) return null;
    if (session.expiresAt <= now) { this.clearPairing(); return null; }
    return session;
  }

  clearPairing() { try { fs.unlinkSync(this.file("pairing.json")); } catch { /* none active */ } }

  pendingFile(id) { return path.join("pending", `${id}.json`); }

  createPending(request) {
    if (this.listPending().length >= LIMITS.pending) throw new Error("Too many pending requests.");
    const id = crypto.randomBytes(16).toString("hex");
    this.writeJson(this.pendingFile(id), { ...request, id, status: "pending" });
    return id;
  }

  getPending(id) {
    if (!hex(id, 32)) return null;
    try { return this.readJson(this.pendingFile(id), null); } catch { return null; }
  }

  updatePending(id, patch) {
    const current = this.getPending(id);
    if (!current) throw new Error("No such pending request.");
    this.writeJson(this.pendingFile(id), { ...current, ...patch });
  }

  deletePending(id) { if (hex(id, 32)) try { fs.unlinkSync(this.file(this.pendingFile(id))); } catch { /* already gone */ } }

  listPending(now = Date.now()) {
    let names;
    try { names = fs.readdirSync(this.file("pending")); } catch { return []; }
    const result = [];
    for (const name of names.filter((item) => item.endsWith(".json"))) {
      const id = name.replace(/\.json$/, "");
      const item = this.getPending(id);
      if (!item || item.expiresAt <= now) { this.deletePending(id); continue; }
      result.push(item);
    }
    return result;
  }

  findPending(idOrPrefix) {
    const matches = typeof idOrPrefix === "string" && idOrPrefix.length >= 4 ? this.listPending().filter((item) => item.id.startsWith(idOrPrefix)) : [];
    if (matches.length !== 1) throw new Error(matches.length > 1 ? "That id matches more than one request." : "No such pending request.");
    return matches[0];
  }
}

module.exports = { RemoteStore, cleanText, wireNickname };
