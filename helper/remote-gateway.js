"use strict";

const fs = require("node:fs");
const https = require("node:https");
const os = require("node:os");
const ipc = require("./remote-ipc");
const { RemoteStore, cleanText } = require("./remote-store");
const P = require("./remote-protocol");

const { LIMITS } = P;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const hex = (value, size) => typeof value === "string" && new RegExp(`^[0-9a-f]{${size}}$`).test(value);
const ROUTES = new Set(["GET /v1/hello", "POST /v1/pair", "POST /v1/pair/status", "GET /v1/events", "GET /v1/summary",
  "POST /v1/status", "DELETE /v1/device"]);

// Tailscale addresses are in 100.64.0.0/10 (CGNAT range) or fd7a:115c:a1e0::/48. Only IPv4 is bound in Phase 1.
function tailnetAddress(interfaces = os.networkInterfaces()) {
  for (const entries of Object.values(interfaces)) {
    for (const entry of entries || []) {
      if (entry.family !== "IPv4" || entry.internal) continue;
      const [a, b] = entry.address.split(".").map(Number);
      if (a === 100 && b >= 64 && b <= 127) return entry.address;
    }
  }
  return null;
}

class Gateway {
  constructor({ store, log = () => {}, now = () => Date.now(), runtime = "dev", health = () => null, targets = () => [], nicknames = () => new Map(),
    getAddress = () => tailnetAddress(), socketFile } = {}) {
    this.store = store instanceof RemoteStore ? store : new RemoteStore(store);
    this.log = log;
    this.now = now;
    this.runtime = runtime;
    this.health = health;
    this.targets = targets;
    this.nicknames = nicknames;
    this.getAddress = getAddress;
    this.socketFile = socketFile;
    this.streams = new Map();
    this.nonces = new Map();
    this.failures = new Map();
    this.attempts = new Map();
    this.recent = [];
    this.seen = {};
    this.seenDirty = false;
    this.server = null;
    this.listening = null;
    this.receiver = null;
    this.timers = [];
    this.statusKey = "";
  }

  // ---- lifecycle -------------------------------------------------------------------------------------------

  async start() {
    this.store.ensure();
    if (this.socketFile !== null) {
      this.receiver = await ipc.listen(this.socketFile ?? ipc.socketPath(this.store.dir), (message) => this.ingest(message));
    }
    this.seen = this.store.seen();
    this.timers.push(setInterval(() => this.reconcile().catch(() => {}), 3000),
      setInterval(() => this.sweep(), 1000), setInterval(() => this.heartbeat(), LIMITS.heartbeatMs));
    await this.reconcile();
  }

  async stop() {
    for (const timer of this.timers) clearInterval(timer);
    this.timers = [];
    await this.stopListening();
    if (this.receiver) await new Promise((resolve) => this.receiver.close(resolve));
    this.receiver = null;
    this.publishStatus("stopped");
  }

  async reconcile() {
    const state = this.store.stateOrOff();
    const desired = state.enabled ? this.getAddress() : null;
    if (this.listening && (!desired || desired !== this.listening.host || state.port !== this.listening.port)) await this.stopListening();
    let status = !state.enabled ? "disabled" : !desired ? "waiting-for-tailscale" : "listening";
    if (!this.listening && desired) {
      try { await this.listen(desired, state.port); } catch (error) {
        status = "error";
        this.log(`gateway: cannot listen (${error.code || "error"})`);
      }
    }
    this.publishStatus(status);
  }

  publishStatus(state) {
    const key = `${state}|${this.listening?.host}|${this.listening?.port}`;
    if (key !== this.statusKey) this.log(`gateway: ${state}`);
    this.statusKey = key;
    try {
      this.store.writeJson("status.json", { pid: process.pid, updated_at: new Date(this.now()).toISOString(), state,
        address: this.listening?.host ?? null, port: this.listening?.port ?? null, streams: this.streams.size });
    } catch { /* status is informational */ }
  }

  async listen(host, port) {
    const identity = this.store.identity();
    if (!identity) throw new Error("No server identity.");
    const server = https.createServer({ key: identity.keyPem, cert: identity.certPem, minVersion: "TLSv1.3", maxHeaderSize: LIMITS.headers },
      (req, res) => { this.handle(req, res).catch(() => { try { res.writeHead(500).end(); } catch { /* connection gone */ } }); });
    server.headersTimeout = 10000;
    server.requestTimeout = 15000;
    server.keepAliveTimeout = 5000;
    server.maxConnections = 64;
    server.on("clientError", (_error, socket) => socket.destroy());
    server.on("tlsClientError", (_error, socket) => socket.destroy());
    server.on("secureConnection", (socket) => socket.setKeepAlive(true, 15000));
    await new Promise((resolve, reject) => {
      server.once("error", reject);
      server.listen(port, host, () => { server.removeListener("error", reject); resolve(); });
    });
    server.on("error", () => {});
    this.server = server;
    this.fingerprint = identity.fingerprint;
    this.listening = { host, port: server.address().port };
  }

  async stopListening() {
    for (const entry of this.streams.values()) { try { entry.res.end(); } catch { /* closed */ } }
    this.streams.clear();
    if (this.server) {
      const server = this.server;
      this.server = null;
      this.listening = null;
      server.closeAllConnections();
      await new Promise((resolve) => server.close(resolve));
    }
  }

  // ---- watcher input -----------------------------------------------------------------------------------------

  // Strictly validated: only an id, an allowed event type, a time and an opaque target id are accepted.
  ingest(message) {
    if (!message || typeof message !== "object" || Array.isArray(message)) return;
    if (Object.keys(message).some((key) => !["id", "event", "observed_at", "target"].includes(key))) return;
    if (typeof message.id !== "string" || !UUID.test(message.id) || !P.FORWARDABLE.includes(message.event) ||
        !hex(message.target, 32) || typeof message.observed_at !== "string" || message.observed_at.length > 40) return;
    const observed = new Date(message.observed_at);
    if (Number.isNaN(observed.getTime())) return;
    const state = this.store.stateOrOff();
    if (!state.enabled || !state.eventTypes.includes(message.event) || this.recent.includes(message.id)) return;
    this.recent = [...this.recent, message.id].slice(-200);
    const event = { v: P.PROTOCOL_MAX, type: "event", id: message.id, event: message.event, observed_at: observed.toISOString(),
      sent_at: new Date(this.now()).toISOString(), target: message.target };
    let nickname;
    try { nickname = this.nicknames().get(message.target); } catch { /* no label is better than no event */ }
    if (nickname) event.target_name = nickname;
    const frame = `event: event\ndata: ${JSON.stringify(event)}\n\n`;
    const now = this.now();
    for (const [id, entry] of this.streams) {
      entry.times = entry.times.filter((time) => now - time < LIMITS.eventWindowMs);
      if (entry.times.length >= LIMITS.eventBurst) continue;
      entry.times.push(now);
      this.write(id, entry, frame);
    }
  }

  write(id, entry, frame) {
    try {
      if (entry.res.writableLength > 64 * 1024) { entry.res.end(); this.streams.delete(id); return; }
      entry.res.write(frame);
    } catch { this.streams.delete(id); }
  }

  heartbeat() {
    for (const [id, entry] of this.streams) this.write(id, entry, ": heartbeat\n\n");
  }

  sweep() {
    const now = this.now();
    for (const [id, entry] of this.streams) {
      if (!this.store.findDevice(id)) {
        try { entry.res.write("event: removed\ndata: {\"type\":\"removed\"}\n\n"); entry.res.end(); } catch { /* closed */ }
        this.streams.delete(id);
        this.log("gateway: a device was removed; its stream was closed");
      }
    }
    for (const [nonce, expires] of this.nonces) if (expires <= now) this.nonces.delete(nonce);
    for (const [ip, item] of this.failures) if (now - item.start > LIMITS.authWindowMs * 5) this.failures.delete(ip);
    this.store.listPending(now);
    const session = this.store.pairing(now);
    for (const id of this.attempts.keys()) if (!session || session.id !== id) this.attempts.delete(id);
    if (this.seenDirty) {
      this.seenDirty = false;
      for (const id of Object.keys(this.seen)) if (!this.store.findDevice(id)) delete this.seen[id];
      try { this.store.saveSeen(this.seen); } catch { /* informational */ }
    }
  }

  // ---- HTTP --------------------------------------------------------------------------------------------------

  blocked(ip) {
    const item = this.failures.get(ip);
    return Boolean(item && this.now() - item.start < LIMITS.authWindowMs && item.count >= LIMITS.authFailures);
  }

  fail(ip) {
    const now = this.now();
    const item = this.failures.get(ip);
    if (!item || now - item.start >= LIMITS.authWindowMs) this.failures.set(ip, { start: now, count: 1 });
    else item.count++;
  }

  async handle(req, res) {
    const ip = req.socket.remoteAddress || "unknown";
    const reply = (status, body, headers = {}) => {
      const data = JSON.stringify(body);
      res.writeHead(status, { "Content-Type": "application/json", "Content-Length": Buffer.byteLength(data),
        "Cache-Control": "no-store", "X-Content-Type-Options": "nosniff", ...headers });
      res.end(data);
    };
    const route = `${req.method} ${req.url}`;
    if (!ROUTES.has(route)) return reply(404, { error: "not-found" });
    if (route === "GET /v1/hello") return reply(200, P.hello());
    if (this.blocked(ip)) return reply(429, { error: "too-many-attempts" }, { "Retry-After": "60" });
    let body;
    try { body = await this.readBody(req); } catch { res.setHeader("Connection", "close"); return reply(413, { error: "too-large" }); }
    if (route === "POST /v1/pair") return this.pair(body, ip, reply);
    if (route === "POST /v1/pair/status") return this.pairStatus(body, ip, reply);
    const device = this.authenticate(req, body, ip);
    if (!device) return reply(401, { error: "unauthorized" });
    const version = this.negotiateHeaders(req);
    if (!version.ok) return reply(version.status, this.versionError(version));
    this.touch(device, { protocol: version.version });
    if (route === "GET /v1/events") return this.stream(res, device, version.version);
    if (route === "GET /v1/summary") return this.summary(reply, version.version);
    if (route === "POST /v1/status") return this.clientStatus(device, body, reply);
    this.store.removeDevice(device.id);
    this.log("gateway: a device removed itself");
    reply(200, { ok: true });
    this.sweep();
  }

  readBody(req) {
    return new Promise((resolve, reject) => {
      const chunks = [];
      let size = 0;
      if (Number(req.headers["content-length"] || 0) > LIMITS.body) { reject(new Error("too large")); return; }
      req.on("data", (chunk) => {
        size += chunk.length;
        if (size > LIMITS.body) { reject(new Error("too large")); req.destroy(); return; }
        chunks.push(chunk);
      });
      req.on("end", () => resolve(Buffer.concat(chunks).toString("utf8")));
      req.on("error", reject);
    });
  }

  versionError(result) {
    const body = { error: result.error, protocol_min: P.PROTOCOL_MIN, protocol_max: P.PROTOCOL_MAX };
    body.message = result.error === "upgrade-required" ? "Update Snapchat Notify Remote to continue." :
      result.error === "server-update-required" ? "Update the server first." : "Invalid protocol range.";
    return body;
  }

  negotiateHeaders(req) {
    const min = req.headers["x-protocol-min"] === undefined ? 1 : Number(req.headers["x-protocol-min"]);
    const max = req.headers["x-protocol-max"] === undefined ? min : Number(req.headers["x-protocol-max"]);
    return P.negotiate(min, max);
  }

  authenticate(req, body, ip) {
    const header = (name) => (typeof req.headers[name] === "string" ? req.headers[name] : "");
    const deviceId = header("x-device");
    const time = header("x-time");
    const nonce = header("x-nonce");
    const signature = header("x-signature");
    const now = this.now();
    const device = hex(deviceId, 32) ? this.store.findDevice(deviceId) : null;
    const valid = device && /^\d{10,13}$/.test(time) && Math.abs(now / 1000 - Number(time)) <= LIMITS.skewSeconds &&
      /^[A-Za-z0-9_-]{16,64}$/.test(nonce) && !this.nonces.has(`${deviceId}:${nonce}`) &&
      P.verifySignature(device.publicKey, { method: req.method, path: req.url, time, nonce, body, fingerprint: this.fingerprint }, signature);
    if (!valid) { this.fail(ip); return null; }
    this.nonces.set(`${deviceId}:${nonce}`, now + LIMITS.nonceSeconds * 1000);
    if (this.nonces.size > 20000) this.nonces.delete(this.nonces.keys().next().value);
    return device;
  }

  touch(device, extra = {}) {
    this.seen[device.id] = { ...this.seen[device.id], ...extra, lastSeen: new Date(this.now()).toISOString() };
    this.seenDirty = true;
  }

  json(body) {
    try {
      const value = JSON.parse(body);
      return value && typeof value === "object" && !Array.isArray(value) ? value : null;
    } catch { return null; }
  }

  pair(body, ip, reply) {
    const input = this.json(body);
    const publicKey = input?.publicKey;
    const nickname = cleanText(input?.nickname, 64);
    const hostname = cleanText(input?.hostname, 128);
    const osName = cleanText(input?.os, 32);
    const clientVersion = cleanText(input?.clientVersion, 32);
    if (!input || typeof publicKey !== "string" || typeof input.proof !== "string" || !nickname || !hostname || !osName || !clientVersion) {
      this.fail(ip);
      return reply(400, { error: "bad-request" });
    }
    try { P.publicKeyObject(publicKey); } catch { this.fail(ip); return reply(400, { error: "bad-request" }); }
    const version = P.negotiate(input.protocol_min ?? 1, input.protocol_max ?? input.protocol_min ?? 1);
    if (!version.ok) return reply(version.status, this.versionError(version));
    const session = this.store.pairing(this.now());
    if (!session) { this.fail(ip); return reply(409, { error: "no-pairing-session" }); }
    const expected = P.pairingProof(session.code, this.fingerprint, publicKey);
    if (!P.safeEqual(expected, input.proof)) {
      this.fail(ip);
      const used = (this.attempts.get(session.id) ?? 0) + 1;
      this.attempts.set(session.id, used);
      if (used >= LIMITS.pairAttempts) {
        this.store.clearPairing();
        this.log("gateway: pairing code destroyed after too many wrong attempts");
        return reply(401, { error: "invalid-code", attempts_left: 0 });
      }
      return reply(401, { error: "invalid-code", attempts_left: LIMITS.pairAttempts - used });
    }
    this.store.clearPairing();
    let id;
    try {
      id = this.store.createPending({ publicKey, nickname, hostname, os: osName, clientVersion, protocol: version.version,
        createdAt: new Date(this.now()).toISOString(), expiresAt: this.now() + LIMITS.pairSeconds * 1000 });
    } catch { return reply(429, { error: "too-many-pending" }); }
    this.log("gateway: a pairing request is waiting for owner approval");
    reply(202, { status: "pending", request_id: id, expires_in: LIMITS.pairSeconds, server_fingerprint: this.fingerprint });
  }

  pairStatus(body, ip, reply) {
    const input = this.json(body);
    const item = input && this.store.getPending(input.request_id);
    if (!item || item.expiresAt <= this.now()) { this.fail(ip); return reply(404, { error: "unknown-request" }); }
    if (item.status === "pending") return reply(200, { status: "pending" });
    this.store.deletePending(item.id);
    if (item.status === "approved") return reply(200, { status: "approved", device_id: item.deviceId, protocol: item.protocol,
      server_fingerprint: this.fingerprint });
    reply(200, { status: "denied" });
  }

  stream(res, device, version) {
    const previous = this.streams.get(device.id);
    if (previous) {
      try { previous.res.write("event: replaced\ndata: {\"type\":\"replaced\"}\n\n"); previous.res.end(); } catch { /* closed */ }
    }
    res.writeHead(200, { "Content-Type": "text/event-stream", "Cache-Control": "no-store", Connection: "keep-alive",
      "X-Content-Type-Options": "nosniff" });
    res.socket.setTimeout(0);
    const entry = { res, times: [] };
    this.streams.set(device.id, entry);
    res.write(`event: hello\ndata: ${JSON.stringify({ v: version, type: "hello", ...P.hello(), protocol: version })}\n\n`);
    res.on("close", () => { if (this.streams.get(device.id) === entry) this.streams.delete(device.id); });
  }

  summary(reply, version) {
    const state = this.store.stateOrOff();
    let nicknames = new Map();
    try { nicknames = this.nicknames(); } catch { /* labels are optional */ }
    reply(200, { v: version, product: P.PRODUCT, runtime: this.runtime,
      protocol: { min: P.PROTOCOL_MIN, max: P.PROTOCOL_MAX, negotiated: version },
      watcher: this.health() ?? { state: "unknown" },
      targets: this.targets().map((target) => ({ id: target.id, enabled: target.enabled, ...(nicknames.get(target.id) ? { label: nicknames.get(target.id) } : {}) })),
      forwarded: state.eventTypes });
  }

  // Only labels and flags are kept: never command lines, paths or arguments.
  clientStatus(device, body, reply) {
    const input = this.json(body);
    if (!input) return reply(400, { error: "bad-request" });
    const commands = Array.isArray(input.commands) ? input.commands.slice(0, 20).map((item) => ({
      label: cleanText(item?.label, 64), enabled: item?.enabled === true,
      eventTypes: Array.isArray(item?.eventTypes) ? item.eventTypes.filter((type) => P.FORWARDABLE.includes(type)) : []
    })).filter((item) => item.label) : [];
    this.touch(device, { clientVersion: cleanText(input.clientVersion, 32), os: cleanText(input.os, 32), commands });
    reply(200, { ok: true });
  }
}

function runtimeId(runtimeRoot) {
  try {
    const manifest = JSON.parse(fs.readFileSync(`${runtimeRoot}/manifest.json`, "utf8"));
    return typeof manifest.bundle === "string" ? manifest.bundle.slice(0, 12) : "dev";
  } catch { return "dev"; }
}

module.exports = { Gateway, tailnetAddress, runtimeId };
