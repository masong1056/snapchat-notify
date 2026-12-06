"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const crypto = require("node:crypto");
const fs = require("node:fs");
const https = require("node:https");
const net = require("node:net");
const os = require("node:os");
const path = require("node:path");
const { execFileSync, spawn } = require("node:child_process");
const { createServerIdentity, fingerprintOfPem, shortFingerprint } = require("../remote-cert");
const P = require("../remote-protocol");
const { RemoteStore, wireNickname } = require("../remote-store");
const { targetNicknames } = require("../remote-service");
const { Contacts } = require("../contacts");
const { Gateway, tailnetAddress } = require("../remote-gateway");
const { createPublisher } = require("../remote-publisher");
const ipc = require("../remote-ipc");
const { manageRemoteAgent, definition, LABEL } = require("../remote-agent");
const { manageAgents, definitions } = require("../agents");
const { validateConfig } = require("../config");
const { Pipeline } = require("../pipeline");

const cli = path.join(__dirname, "..", "cli.js");
const targetUuid = "55555555-5555-4555-8555-555555555555";
const temporary = (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "snap-remote-"));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  return dir;
};
const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
async function until(check, ms = 5000) {
  const end = Date.now() + ms;
  for (;;) {
    const value = await check();
    if (value) return value;
    if (Date.now() > end) throw new Error("Timed out waiting.");
    await wait(25);
  }
}

function request(port, { method = "GET", url = "/v1/hello", headers = {}, body = "" } = {}) {
  return new Promise((resolve, reject) => {
    const req = https.request({ host: "127.0.0.1", port, method, path: url, rejectUnauthorized: false, agent: false, headers: {
      ...(body ? { "Content-Type": "application/json", "Content-Length": Buffer.byteLength(body) } : {}), ...headers } }, (res) => {
      const fingerprint = P.sha256hex(res.socket.getPeerCertificate().raw);
      const protocol = res.socket.getProtocol();
      let text = "";
      res.setEncoding("utf8");
      res.on("data", (chunk) => { text += chunk; });
      res.on("end", () => resolve({ status: res.statusCode, text, json: () => JSON.parse(text), fingerprint, protocol }));
    });
    req.on("error", reject);
    req.end(body);
  });
}

async function setup(t, options = {}) {
  const dir = temporary(t);
  const store = new RemoteStore(path.join(dir, "remote"));
  store.enable();
  const clock = { t: Date.now() };
  const logs = [];
  const gateway = new Gateway({ store, log: (line) => logs.push(line), now: () => clock.t, socketFile: null,
    health: () => ({ state: "healthy" }), targets: () => [{ id: "a".repeat(32), enabled: true }], ...options });
  await gateway.listen("127.0.0.1", 0);
  t.after(() => gateway.stopListening());
  const port = gateway.listening.port;
  const fingerprint = store.identity().fingerprint;
  const signed = (device, { method = "GET", url = "/v1/summary", body = "", extra = {}, time, nonce } = {}) => {
    const stamp = String(time ?? Math.floor(clock.t / 1000));
    const salt = nonce ?? crypto.randomBytes(16).toString("base64url");
    return { method, url, body, headers: { "x-device": device.id, "x-time": stamp, "x-nonce": salt,
      "x-signature": P.signRequest(device.privateKey, { method, path: url, time: stamp, nonce: salt, body, fingerprint }), ...extra } };
  };
  const pair = async (extra = {}) => {
    const session = store.startPairing(clock.t);
    const keys = P.generateDeviceKeys();
    const body = JSON.stringify({ publicKey: keys.publicKey, nickname: "Test laptop", hostname: "host.local", os: "macOS", clientVersion: "1.2.0",
      protocol_min: 1, protocol_max: 1, proof: P.pairingProof(session.code, fingerprint, keys.publicKey), ...extra });
    const response = await request(port, { method: "POST", url: "/v1/pair", body });
    return { session, keys, response };
  };
  const approve = async (keys, response) => {
    const id = response.json().request_id;
    const pending = store.getPending(id);
    const deviceId = crypto.randomBytes(16).toString("hex");
    store.addDevice({ id: deviceId, publicKey: pending.publicKey, nickname: pending.nickname, hostname: pending.hostname, os: pending.os,
      clientVersion: pending.clientVersion, createdAt: new Date(clock.t).toISOString(), pinnedProtocol: 1 });
    store.updatePending(id, { status: "approved", deviceId, expiresAt: clock.t + 300000 });
    return { id: deviceId, privateKey: keys.privateKey, requestId: id };
  };
  const pairedDevice = async () => { const { keys, response } = await pair(); return approve(keys, response); };
  const stream = (device) => new Promise((resolve, reject) => {
    const { url, headers } = signed(device, { url: "/v1/events" });
    const frames = [];
    const handle = { frames, closed: false };
    const req = https.request({ host: "127.0.0.1", port, path: url, rejectUnauthorized: false, headers }, (res) => {
      handle.status = res.statusCode;
      res.setEncoding("utf8");
      res.on("data", (chunk) => frames.push(chunk));
      res.on("close", () => { handle.closed = true; });
      handle.req = req;
      resolve(handle);
    });
    req.on("error", () => { handle.closed = true; });
    req.end();
    t.after(() => req.destroy());
  });
  return { dir, store, clock, logs, gateway, port, fingerprint, signed, pair, approve, pairedDevice, stream };
}

// ---- spike (b): certificate from Node built-ins -------------------------------------------------------------

test("a hand-built self-signed ECDSA certificate is valid X.509 and serves TLS 1.3 with a pinnable fingerprint", async (t) => {
  const identity = createServerIdentity();
  const cert = new crypto.X509Certificate(identity.certPem);
  assert.equal(cert.ca, false);
  assert.equal(cert.verify(cert.publicKey), true);
  assert.equal(cert.checkPrivateKey(crypto.createPrivateKey(identity.keyPem)), true);
  assert.match(cert.subject, /Snapchat Notify Remote/);
  assert.equal(cert.publicKey.asymmetricKeyDetails.namedCurve, "prime256v1");
  assert.ok(Date.parse(cert.validTo) > Date.now() + 9 * 365 * 86400000);
  assert.match(fingerprintOfPem(identity.certPem), /^[0-9a-f]{64}$/);
  assert.match(shortFingerprint(fingerprintOfPem(identity.certPem)), /^([0-9a-f]{4} ){5}[0-9a-f]{4}$/);
  if (fs.existsSync("/usr/bin/openssl")) {
    const dir = temporary(t);
    fs.writeFileSync(path.join(dir, "c.pem"), identity.certPem);
    const text = execFileSync("/usr/bin/openssl", ["x509", "-in", path.join(dir, "c.pem"), "-noout", "-text"]).toString();
    assert.match(text, /ecdsa-with-SHA256/);
  }
  const context = await setup(t);
  const response = await request(context.port);
  assert.equal(response.protocol, "TLSv1.3");
  assert.equal(response.fingerprint, context.fingerprint);
});

// ---- protocol ------------------------------------------------------------------------------------------------

test("pairing codes avoid ambiguous characters and proofs are bound to the server fingerprint and the key", () => {
  for (let index = 0; index < 200; index++) {
    const code = P.generateCode();
    assert.match(code, /^[A-HJKMNP-Z2-9]{8}$/);
    assert.equal(P.validCode(code), true);
  }
  const keys = P.generateDeviceKeys();
  const proof = P.pairingProof("ABCD2345", "f".repeat(64), keys.publicKey);
  assert.match(proof, /^[0-9a-f]{64}$/);
  assert.notEqual(proof, P.pairingProof("ABCD2345", "e".repeat(64), keys.publicKey));
  assert.notEqual(proof, P.pairingProof("ABCD2346", "f".repeat(64), keys.publicKey));
  assert.notEqual(proof, P.pairingProof("ABCD2345", "f".repeat(64), P.generateDeviceKeys().publicKey));
  assert.equal(proof, P.pairingProof("abcd-2345", "f".repeat(64), keys.publicKey));
});

test("protocol negotiation covers compatible, old, new and invalid clients", () => {
  assert.deepEqual(P.negotiate(1, 1, 1, 1), { ok: true, version: 1 });
  assert.deepEqual(P.negotiate(1, 5, 2, 3), { ok: true, version: 3 });
  assert.deepEqual(P.negotiate(1, 2, 1, 3), { ok: true, version: 2 });
  assert.equal(P.negotiate(1, 1, 2, 3).status, 426);
  assert.equal(P.negotiate(1, 1, 2, 3).error, "upgrade-required");
  assert.equal(P.negotiate(4, 6, 1, 3).status, 409);
  assert.equal(P.negotiate(4, 6, 1, 3).error, "server-update-required");
  assert.equal(P.negotiate(3, 2).ok, false);
  assert.equal(P.negotiate("1", 1).ok, false);
  assert.deepEqual(Object.keys(P.hello()).sort(), ["capabilities", "product", "protocol_max", "protocol_min"]);
  assert.deepEqual(P.hello().capabilities, []);
});

// ---- gateway over real TLS ------------------------------------------------------------------------------------

test("hello is unauthenticated and minimal; unknown routes, queries and bad methods are refused", async (t) => {
  const { port } = await setup(t);
  const hello = await request(port);
  assert.equal(hello.status, 200);
  assert.deepEqual(hello.json(), P.hello());
  assert.equal((await request(port, { url: "/v1/devices" })).status, 404);
  assert.equal((await request(port, { url: "/v1/hello?x=1" })).status, 404);
  assert.equal((await request(port, { method: "POST", url: "/v1/hello" })).status, 404);
  assert.equal((await request(port, { url: "/v1/summary" })).status, 401);
  assert.equal((await request(port, { url: "/v1/events" })).status, 401);
});

test("pairing, owner approval, signed requests, SSE delivery and no leaked fields end to end", async (t) => {
  const nicknames = new Map();
  const ctx = await setup(t, { nicknames: () => nicknames });
  const { session, keys, response } = await ctx.pair();
  assert.equal(response.status, 202);
  assert.equal(response.json().status, "pending");
  assert.equal(response.json().server_fingerprint, ctx.fingerprint);
  assert.equal(ctx.store.pairing(ctx.clock.t), null, "the code is single use");
  const request1 = response.json().request_id;
  assert.equal((await request(ctx.port, { method: "POST", url: "/v1/pair/status", body: JSON.stringify({ request_id: request1 }) })).json().status, "pending");
  assert.equal(ctx.store.devicesOrEmpty().length, 0, "nothing is trusted before the owner approves");
  const device = await ctx.approve(keys, response);
  const status = await request(ctx.port, { method: "POST", url: "/v1/pair/status", body: JSON.stringify({ request_id: request1 }) });
  assert.equal(status.json().status, "approved");
  assert.equal(status.json().device_id, device.id);
  const { url, headers } = ctx.signed(device);
  const summary = await request(ctx.port, { url, headers });
  assert.equal(summary.status, 200);
  const body = summary.json();
  assert.deepEqual(Object.keys(body).sort(), ["forwarded", "product", "protocol", "runtime", "targets", "v", "watcher"]);
  assert.deepEqual(body.forwarded, ["chat", "snap", "calling", "missed_call"]);
  assert.deepEqual(body.watcher, { state: "healthy" });
  assert.equal(session.code.length, 8);

  const stream = await ctx.stream(device);
  await until(() => stream.frames.join("").includes("event: hello"));
  const id = crypto.randomUUID();
  const target = "b".repeat(32);
  nicknames.set(target, "Best friend");
  ctx.store.setLabel(target, "Old label that must be ignored");
  ctx.gateway.ingest({ id, event: "snap", observed_at: "2026-01-01T12:00:00.000Z", target });
  ctx.gateway.ingest({ id: crypto.randomUUID(), event: "typing", observed_at: "2026-01-01T12:00:00.000Z", target });
  ctx.gateway.ingest({ id: crypto.randomUUID(), event: "chat", observed_at: "2026-01-01T12:00:00.000Z", target, title: "Avery" });
  ctx.gateway.ingest({ id, event: "snap", observed_at: "2026-01-01T12:00:00.000Z", target });
  await until(() => stream.frames.join("").includes("event: event"));
  const text = stream.frames.join("");
  const events = text.split("\n\n").filter((frame) => frame.startsWith("event: event")).map((frame) => JSON.parse(frame.split("data: ")[1]));
  assert.equal(events.length, 1, "typing, extra fields and duplicates are not delivered");
  assert.deepEqual(Object.keys(events[0]).sort(), ["event", "id", "observed_at", "sent_at", "target", "target_name", "type", "v"]);
  assert.equal(events[0].target_name, "Best friend");
  assert.equal(events[0].event, "snap");
  assert.equal(/Avery|command|script|shortcut/i.test(text), false);

  ctx.clock.t += 1000;
  ctx.gateway.heartbeat();
  await until(() => stream.frames.join("").includes(": heartbeat"));
});

test("wrong pairing codes are limited to five tries, then the session is destroyed", async (t) => {
  const ctx = await setup(t);
  const session = ctx.store.startPairing(ctx.clock.t);
  const keys = P.generateDeviceKeys();
  const send = (code) => request(ctx.port, { method: "POST", url: "/v1/pair", body: JSON.stringify({ publicKey: keys.publicKey, nickname: "x", hostname: "h", os: "macOS",
    clientVersion: "1", proof: P.pairingProof(code, ctx.fingerprint, keys.publicKey) }) });
  const wrong = session.code[0] === "A" ? "BBBBBBBB" : "AAAAAAAA";
  for (let attempt = 1; attempt <= 5; attempt++) {
    const reply = await send(wrong);
    assert.equal(reply.status, 401);
    assert.equal(reply.json().attempts_left, 5 - attempt);
  }
  assert.equal(ctx.store.pairing(ctx.clock.t), null);
  assert.equal((await send(session.code)).status, 409, "the right code no longer works");
  assert.equal(ctx.store.listPending().length, 0);
});

test("a pairing code cannot be used after it expires, and a second use is refused", async (t) => {
  const ctx = await setup(t);
  const first = await ctx.pair();
  assert.equal(first.response.status, 202);
  const reuse = await request(ctx.port, { method: "POST", url: "/v1/pair", body: JSON.stringify({ publicKey: first.keys.publicKey, nickname: "x", hostname: "h", os: "macOS",
    clientVersion: "1", proof: P.pairingProof(first.session.code, ctx.fingerprint, first.keys.publicKey) }) });
  assert.equal(reuse.status, 409);
  const second = ctx.store.startPairing(ctx.clock.t);
  ctx.clock.t += 301000;
  const keys = P.generateDeviceKeys();
  const late = await request(ctx.port, { method: "POST", url: "/v1/pair", body: JSON.stringify({ publicKey: keys.publicKey, nickname: "x", hostname: "h", os: "macOS",
    clientVersion: "1", proof: P.pairingProof(second.code, ctx.fingerprint, keys.publicKey) }) });
  assert.equal(late.status, 409);
});

test("a proof made for a different certificate (a man in the middle) does not pair", async (t) => {
  const ctx = await setup(t);
  const session = ctx.store.startPairing(ctx.clock.t);
  const keys = P.generateDeviceKeys();
  const reply = await request(ctx.port, { method: "POST", url: "/v1/pair", body: JSON.stringify({ publicKey: keys.publicKey, nickname: "x", hostname: "h", os: "macOS",
    clientVersion: "1", proof: P.pairingProof(session.code, "0".repeat(64), keys.publicKey) }) });
  assert.equal(reply.status, 401);
  assert.equal(ctx.store.listPending().length, 0);
});

test("the label sent to devices is the live nickname; no nickname means no label, and a failing lookup never drops the event", async (t) => {
  const nicknames = new Map();
  let broken = false;
  const ctx = await setup(t, { nicknames: () => { if (broken) throw new Error("contacts exploded"); return nicknames; } });
  const device = await ctx.pairedDevice();
  const stream = await ctx.stream(device);
  await until(() => stream.frames.join("").includes("event: hello"));
  const target = "a".repeat(32);
  const send = (event) => ctx.gateway.ingest({ id: crypto.randomUUID(), event, observed_at: "2026-01-01T12:00:00.000Z", target });
  const delivered = () => stream.frames.join("").split("\n\n").filter((frame) => frame.startsWith("event: event")).map((frame) => JSON.parse(frame.split("data: ")[1]));
  ctx.store.setLabel(target, "Legacy label");

  send("chat");
  nicknames.set(target, "Sam");
  send("snap");
  nicknames.set(target, "Sammy");
  send("calling");
  nicknames.delete(target);
  send("missed_call");
  broken = true;
  send("chat");
  await until(() => delivered().length === 5);
  assert.deepEqual(delivered().map((event) => event.target_name), [undefined, "Sam", "Sammy", undefined, undefined]);
  assert.equal(delivered().every((event) => event.target === target), true, "the opaque id is always sent");
  assert.equal(stream.frames.join("").includes("Legacy label"), false, "an old stored label is ignored");

  nicknames.set(target, "Sam");
  broken = false;
  const { url, headers } = ctx.signed(device);
  assert.equal((await request(ctx.port, { url, headers })).json().targets[0].label, "Sam");
  nicknames.delete(target);
  const second = ctx.signed(device);
  assert.equal("label" in (await request(ctx.port, { url: second.url, headers: second.headers })).json().targets[0], false);
});

test("nicknames come only from what the owner typed in People, never the Snapchat name", (t) => {
  const home = temporary(t);
  const data = path.join(home, "data");
  fs.mkdirSync(data);
  const config = { targets: [
    { uuid: targetUuid, displayName: "Snapchat Title", confirmed: true, enabled: true },
    { uuid: "66666666-6666-4666-8666-666666666666", displayName: "Other Title", confirmed: true, enabled: true },
    { uuid: "77777777-7777-4777-8777-777777777777", displayName: "Third Title", confirmed: true, enabled: true }] };
  fs.writeFileSync(path.join(home, "config.json"), JSON.stringify(config));
  const store = new RemoteStore(path.join(data, "remote"));
  store.enable();
  const idOf = (uuid) => store.targetId(uuid);
  assert.equal(targetNicknames(store, home, data).size, 0, "no contacts file yet");

  const contacts = new Contacts(path.join(data, "contacts.sqlite"));
  contacts.observe(targetUuid, "Snapchat Title");
  contacts.observe("66666666-6666-4666-8666-666666666666", "Other Title");
  contacts.nicknameCurrent("66666666-6666-4666-8666-666666666666", "  Pal ");
  contacts.close();
  const first = targetNicknames(store, home, data);
  assert.equal(first.has(idOf(targetUuid)), false, "an observed Snapchat name is not a nickname");
  assert.equal(first.get(idOf("66666666-6666-4666-8666-666666666666")), "Pal");
  assert.equal(first.has(idOf("77777777-7777-4777-8777-777777777777")), false);
  assert.equal(JSON.stringify([...first]).includes("Snapchat Title"), false);

  const again = new Contacts(path.join(data, "contacts.sqlite"));
  again.nicknameCurrent(targetUuid, "Avery nickname");
  again.nicknameCurrent("66666666-6666-4666-8666-666666666666", "Pal 2");
  again.close();
  const second = targetNicknames(store, home, data);
  assert.equal(second.get(idOf(targetUuid)), "Avery nickname", "a nickname added later is picked up without a restart");
  assert.equal(second.get(idOf("66666666-6666-4666-8666-666666666666")), "Pal 2", "an edited nickname is picked up");
});

test("a nickname is made safe for the wire: control characters refused, cut to 64 characters and 64 bytes", () => {
  assert.equal(wireNickname("  Sam "), "Sam");
  assert.equal(wireNickname("a\nb"), null);
  assert.equal(wireNickname("a\u202eb"), null);
  assert.equal(wireNickname(""), null);
  assert.equal(wireNickname("   "), null);
  assert.equal(wireNickname(undefined), null);
  assert.equal(wireNickname("x".repeat(100)), "x".repeat(64));
  const emoji = wireNickname("😀".repeat(40));
  assert.ok(Buffer.byteLength(emoji) <= 64 && emoji.length <= 64);
  assert.equal(emoji, "😀".repeat(16));
  const accents = wireNickname("é".repeat(60));
  assert.ok(Buffer.byteLength(accents) <= 64);
  assert.equal(accents, "é".repeat(32));
});

test("signed requests reject replays, stale times, bad signatures, tampered bodies and unknown or removed devices", async (t) => {
  const ctx = await setup(t);
  const device = await ctx.pairedDevice();
  const call = (options) => { const { url, headers, body, method } = ctx.signed(device, options); return request(ctx.port, { method, url, headers, body }); };
  assert.equal((await call()).status, 200);
  const once = ctx.signed(device, { nonce: "replayreplayreplay1" });
  assert.equal((await request(ctx.port, { url: once.url, headers: once.headers })).status, 200);
  assert.equal((await request(ctx.port, { url: once.url, headers: once.headers })).status, 401, "replay");
  assert.equal((await call({ time: Math.floor(ctx.clock.t / 1000) - 600 })).status, 401, "stale");
  assert.equal((await call({ time: Math.floor(ctx.clock.t / 1000) + 600 })).status, 401, "future");
  const forged = ctx.signed(device);
  forged.headers["x-signature"] = P.b64u(crypto.randomBytes(64));
  assert.equal((await request(ctx.port, { url: forged.url, headers: forged.headers })).status, 401);
  const other = ctx.signed(device, { url: "/v1/summary" });
  assert.equal((await request(ctx.port, { url: "/v1/events", headers: other.headers })).status, 401, "signature is bound to the path");
  const post = ctx.signed(device, { method: "POST", url: "/v1/status", body: "{\"clientVersion\":\"1\"}" });
  assert.equal((await request(ctx.port, { method: "POST", url: post.url, headers: post.headers, body: "{\"clientVersion\":\"2\"}" })).status, 401, "signature is bound to the body");
  assert.equal((await call({ method: "POST", url: "/v1/status", body: JSON.stringify({ clientVersion: "1.2.0", os: "macOS",
    commands: [{ label: "Lights", enabled: true, eventTypes: ["chat"], path: "/secret", args: ["x"] }] }) })).status, 200);
  ctx.gateway.sweep();
  const seen = ctx.store.seen()[device.id];
  assert.deepEqual(seen.commands, [{ label: "Lights", enabled: true, eventTypes: ["chat"] }]);
  const stranger = { id: crypto.randomBytes(16).toString("hex"), privateKey: P.generateDeviceKeys().privateKey };
  assert.equal((await call.call(null, {})).status, 200);
  const unknown = ctx.signed(stranger);
  assert.equal((await request(ctx.port, { url: unknown.url, headers: unknown.headers })).status, 401);
});

test("repeated authentication failures from one address are rate limited", async (t) => {
  const ctx = await setup(t);
  for (let index = 0; index < 10; index++) assert.equal((await request(ctx.port, { url: "/v1/summary" })).status, 401);
  const blocked = await request(ctx.port, { url: "/v1/summary" });
  assert.equal(blocked.status, 429);
  assert.equal((await request(ctx.port)).status, 200, "hello stays available");
  ctx.clock.t += 61000;
  assert.equal((await request(ctx.port, { url: "/v1/summary" })).status, 401);
});

test("oversized bodies are refused", async (t) => {
  const ctx = await setup(t);
  const reply = await request(ctx.port, { method: "POST", url: "/v1/pair", body: "x".repeat(P.LIMITS.body + 1) });
  assert.equal(reply.status, 413);
});

test("Forget Device closes the live stream and blocks the device immediately", async (t) => {
  const ctx = await setup(t);
  const device = await ctx.pairedDevice();
  const stream = await ctx.stream(device);
  await until(() => stream.frames.join("").includes("event: hello"));
  ctx.store.removeDevice(device.id.slice(0, 8));
  ctx.gateway.sweep();
  await until(() => stream.closed);
  assert.match(stream.frames.join(""), /event: removed/);
  const { url, headers } = ctx.signed(device);
  assert.equal((await request(ctx.port, { url, headers })).status, 401);
  assert.equal(ctx.logs.join("\n").includes(device.id), false);
});

test("a device can remove only itself, and a second connection replaces the first", async (t) => {
  const ctx = await setup(t);
  const first = await ctx.pairedDevice();
  const second = await ctx.pairedDevice();
  const one = await ctx.stream(first);
  await until(() => one.frames.join("").includes("event: hello"));
  const two = await ctx.stream(first);
  await until(() => one.closed);
  assert.match(one.frames.join(""), /event: replaced/);
  assert.equal(two.status, 200);
  const del = ctx.signed(first, { method: "DELETE", url: "/v1/device" });
  assert.equal((await request(ctx.port, { method: "DELETE", url: del.url, headers: del.headers })).status, 200);
  assert.equal(ctx.store.devicesOrEmpty().length, 1);
  assert.equal(ctx.store.devicesOrEmpty()[0].id, second.id);
});

test("version negotiation on signed requests: older client works, unsupported ones get a clear refusal", async (t) => {
  const ctx = await setup(t);
  const device = await ctx.pairedDevice();
  const call = (headers) => { const s = ctx.signed(device, { extra: headers }); return request(ctx.port, { url: s.url, headers: s.headers }); };
  assert.equal((await call({})).status, 200);
  const newer = await call({ "x-protocol-min": "1", "x-protocol-max": "9" });
  assert.equal(newer.status, 200);
  assert.equal(newer.json().protocol.negotiated, 1);
  const tooNew = await call({ "x-protocol-min": "2", "x-protocol-max": "3" });
  assert.equal(tooNew.status, 409);
  assert.equal(tooNew.json().error, "server-update-required");
  assert.equal((await call({ "x-protocol-min": "x" })).status, 400);
});

test("nothing is delivered and no events are queued when no device is connected", async (t) => {
  const ctx = await setup(t);
  ctx.gateway.ingest({ id: crypto.randomUUID(), event: "chat", observed_at: new Date().toISOString(), target: "c".repeat(32) });
  const device = await ctx.pairedDevice();
  const stream = await ctx.stream(device);
  await until(() => stream.frames.join("").includes("event: hello"));
  await wait(100);
  assert.equal(stream.frames.join("").includes("event: event"), false);
});

test("the gateway only listens on a Tailscale address and waits when there is none", async (t) => {
  assert.equal(tailnetAddress({ en0: [{ family: "IPv4", address: "192.168.1.5", internal: false }] }), null);
  assert.equal(tailnetAddress({ lo0: [{ family: "IPv4", address: "100.64.0.1", internal: true }] }), null);
  assert.equal(tailnetAddress({ utun4: [{ family: "IPv6", address: "fd7a:115c:a1e0::1", internal: false }] }), null);
  assert.equal(tailnetAddress({ en0: [{ family: "IPv4", address: "100.63.1.1", internal: false }] }), null);
  assert.equal(tailnetAddress({ en0: [{ family: "IPv4", address: "100.128.0.1", internal: false }] }), null);
  assert.equal(tailnetAddress({ utun4: [{ family: "IPv4", address: "100.101.102.103", internal: false }] }), "100.101.102.103");
  const dir = temporary(t);
  const store = new RemoteStore(path.join(dir, "remote"));
  let address = null;
  const logs = [];
  const gateway = new Gateway({ store, socketFile: null, log: (line) => logs.push(line), getAddress: () => address });
  t.after(() => gateway.stopListening());
  await gateway.reconcile();
  assert.equal(store.readJson("status.json").state, "disabled");
  store.enable();
  await gateway.reconcile();
  assert.equal(store.readJson("status.json").state, "waiting-for-tailscale");
  assert.equal(gateway.listening, null);
  address = "127.0.0.1";
  await gateway.reconcile();
  assert.equal(store.readJson("status.json").state, "listening");
  assert.equal(gateway.listening.host, "127.0.0.1");
  store.disable();
  await gateway.reconcile();
  assert.equal(gateway.listening, null);
  assert.equal(store.readJson("status.json").state, "disabled");
  assert.equal(JSON.stringify(logs).includes("fingerprint"), false);
});

test("files and folders are private and logs never contain codes, keys or signatures", async (t) => {
  const ctx = await setup(t);
  const { session, keys, response } = await ctx.pair();
  const device = await ctx.approve(keys, response);
  const { url, headers } = ctx.signed(device);
  await request(ctx.port, { url, headers });
  for (let index = 0; index < 5; index++) await request(ctx.port, { url: "/v1/summary" });
  const dir = path.join(ctx.dir, "remote");
  assert.equal(fs.statSync(dir).mode & 0o777, 0o700);
  for (const name of fs.readdirSync(dir)) {
    const stat = fs.statSync(path.join(dir, name));
    if (stat.isFile()) assert.equal(stat.mode & 0o777, 0o600, name);
  }
  const logs = ctx.logs.join("\n");
  for (const secret of [session.code, keys.publicKey, device.id, headers["x-signature"], "Test laptop", "host.local"]) assert.equal(logs.includes(secret), false);
  const state = fs.readFileSync(path.join(dir, "devices.json"), "utf8");
  assert.equal(state.includes("PRIVATE"), false);
  assert.equal(/privateKey/.test(state), false);
});

// ---- publisher (watcher side) and the isolation guarantee ------------------------------------------------------

function publisherFixture(t, { enabled = true, config } = {}) {
  const dir = temporary(t);
  const store = new RemoteStore(path.join(dir, "remote"));
  if (enabled) store.enable();
  const cfg = config ?? validateConfig({ targets: [{ uuid: targetUuid, displayName: "Avery", confirmed: true, enabled: true }] });
  const sent = [];
  const publish = createPublisher({ config: cfg, dataDir: dir, sender: (file, message) => { sent.push(message); }, now: () => Date.now() + sent.length * 10000 });
  const event = (fields = {}) => ({ record_type: "event", observed_at: new Date().toISOString(), event_type: "chat", is_target: true,
    identity_basis: "uuid-candidate", confidence: "hook-observed", source: "cdp-notification", hook: "page-show-notification", nonce: crypto.randomUUID(), ...fields });
  return { dir, store, cfg, sent, publish, event };
}

test("the publisher forwards only accepted, confirmed target events and only opaque fields", (t) => {
  const { store, cfg, sent, publish, event } = publisherFixture(t);
  publish(event(), cfg.targets[0]);
  assert.equal(sent.length, 1);
  assert.deepEqual(Object.keys(sent[0]).sort(), ["event", "id", "observed_at", "target"]);
  assert.equal(sent[0].target, store.targetId(targetUuid));
  const text = JSON.stringify(sent);
  assert.equal(text.includes(targetUuid), false);
  assert.equal(text.includes("Avery"), false);
  for (const type of ["typing", "unrecognized"]) publish(event({ event_type: type }), cfg.targets[0]);
  publish(event({ is_target: false }), cfg.targets[0]);
  publish(event({ identity_basis: "display-name" }), cfg.targets[0]);
  publish(event({ record_type: "health" }), cfg.targets[0]);
  publish(event({ nonce: "not-a-uuid" }), cfg.targets[0]);
  publish(event(), { ...cfg.targets[0] });
  publish(event(), undefined);
  assert.equal(sent.length, 1);
});

test("the publisher sends nothing while Remote is off, unconfirmed or disabled for the target", (t) => {
  const off = publisherFixture(t, { enabled: false });
  off.publish(off.event(), off.cfg.targets[0]);
  assert.equal(off.sent.length, 0);
  const unconfirmed = publisherFixture(t, { config: validateConfig({ targets: [{ uuid: targetUuid, displayName: "A", confirmed: false, enabled: true }] }) });
  unconfirmed.publish(unconfirmed.event(), unconfirmed.cfg.targets[0]);
  assert.equal(unconfirmed.sent.length, 0);
  const legacy = publisherFixture(t, { config: validateConfig({ targetUuid, confirmedTargetUuid: targetUuid }) });
  legacy.publish(legacy.event());
  assert.equal(legacy.sent.length, 1);
});

test("a failing or throwing publisher cannot change detection, history or the trigger", async (t) => {
  const dir = temporary(t);
  const config = validateConfig({ targetUuid, confirmedTargetUuid: targetUuid });
  const inserted = [];
  class MemoryHistory { insert(record) { inserted.push(record.nonce); return true; } close() {} }
  const labelled = [];
  const pipeline = new Pipeline({ config, log: path.join(dir, "events.jsonl"), rawLog: path.join(dir, "raw.jsonl"),
    database: path.join(dir, "history.sqlite"), stateFile: path.join(dir, "state.json"), HistoryImpl: MemoryHistory,
    labelEvent: (record) => labelled.push(record.nonce), remotePublish: () => { throw new Error("gateway exploded"); } });
  const record = { record_type: "event", observed_at: new Date().toISOString(), event_type: "chat", is_target: true, identity_basis: "uuid-candidate",
    confidence: "hook-observed", source: "cdp-notification", hook: "page-show-notification", nonce: crypto.randomUUID() };
  assert.doesNotThrow(() => pipeline.record(record));
  await pipeline.close();
  assert.deepEqual(inserted, [record.nonce]);
  assert.deepEqual(labelled, [record.nonce]);
  assert.match(fs.readFileSync(path.join(dir, "events.jsonl"), "utf8"), new RegExp(record.nonce));
  const failing = publisherFixture(t);
  const publish = createPublisher({ config: failing.cfg, dataDir: failing.dir, sender: () => { throw new Error("socket"); } });
  assert.doesNotThrow(() => publish(failing.event(), failing.cfg.targets[0]));
  const rejecting = createPublisher({ config: failing.cfg, dataDir: failing.dir, sender: () => Promise.reject(new Error("socket")) });
  assert.doesNotThrow(() => rejecting(failing.event(), failing.cfg.targets[0]));
  await wait(20);
});

test("the Unix socket is private, strictly validated and the sender never throws", async (t) => {
  const dir = fs.mkdtempSync("/tmp/snr-");
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const file = path.join(dir, "gw.sock");
  const received = [];
  const server = await ipc.listen(file, (message) => { received.push(message); });
  t.after(() => server.close());
  assert.equal(fs.statSync(file).mode & 0o777, 0o600);
  await ipc.send(file, { id: "one" });
  const raw = net.createConnection(file);
  raw.on("error", () => {});
  raw.write("not json\n{\"id\":\"two\"}\n");
  raw.end();
  await until(() => received.length === 2);
  assert.deepEqual(received.map((item) => item.id), ["one", "two"]);
  await assert.doesNotReject(ipc.send(path.join(dir, "missing.sock"), { id: "x" }));
  const long = path.join(dir, "x".repeat(120));
  const fallback = ipc.socketPath(long);
  assert.ok(Buffer.byteLength(fallback) <= 100);
  assert.equal(fs.statSync(path.dirname(fallback)).mode & 0o777, 0o700);
  assert.equal(ipc.socketPath(long), fallback);
  fs.rmSync(path.dirname(fallback), { recursive: true, force: true });
});

// ---- launchd agent ---------------------------------------------------------------------------------------------

function agentFixture(t) {
  const dir = temporary(t);
  const loaded = new Set();
  const run = (args) => {
    if (args[0] === "print") return args[1] === "gui/42" || loaded.has(args[1]);
    if (args[0] === "bootstrap") { loaded.add(`gui/42/${path.basename(args[2], ".plist")}`); return true; }
    if (args[0] === "bootout") { loaded.delete(args[1]); return true; }
    throw new Error("Unexpected launchctl call");
  };
  const output = [];
  return { dir, loaded, output, options: { home: path.join(dir, "Home"), repo: path.join(dir, "repo"), node: process.execPath, uid: 42, run,
    print: (line) => output.push(line) } };
}

test("the gateway agent has its own label and ownership record and leaves the two existing agents alone", (t) => {
  const { dir, loaded, options } = agentFixture(t);
  const item = definition(options);
  assert.equal(item.label, "com.snapchat-notify.remote");
  assert.match(item.content, /<string>remote<\/string>\s*<string>serve<\/string>/);
  assert.match(item.content, /<key>KeepAlive<\/key><true\/>/);
  assert.equal(definitions({ ...options, chrome: process.execPath }).length, 2);
  manageRemoteAgent("install", options);
  assert.deepEqual([...loaded], [`gui/42/${LABEL}`]);
  const manifest = path.join(options.repo, "helper", "data", "remote-agent.json");
  assert.equal(fs.statSync(manifest).mode & 0o777, 0o600);
  assert.equal(fs.existsSync(path.join(options.repo, "helper", "data", "agents.json")), false);
  manageRemoteAgent("install", options);
  manageRemoteAgent("uninstall", options);
  assert.equal(loaded.size, 0);
  assert.equal(fs.existsSync(item.file), false);
  assert.equal(fs.existsSync(manifest), false);
  fs.mkdirSync(path.dirname(item.file), { recursive: true });
  fs.writeFileSync(item.file, "someone else's file");
  assert.throws(() => manageRemoteAgent("install", options), /not owned/);
  assert.equal(fs.readFileSync(item.file, "utf8"), "someone else's file");
  assert.ok(dir);
});

test("the existing two-agent ownership manifest still works with the gateway agent installed alongside", (t) => {
  const { dir, loaded, options } = agentFixture(t);
  const chromeOptions = { ...options, chrome: process.execPath };
  manageAgents("install", chromeOptions);
  manageRemoteAgent("install", options);
  assert.equal(loaded.size, 3);
  manageAgents("uninstall", chromeOptions);
  assert.deepEqual([...loaded], [`gui/42/${LABEL}`]);
  manageRemoteAgent("uninstall", options);
  assert.equal(loaded.size, 0);
  assert.ok(dir);
});

// ---- command line and a real gateway process ---------------------------------------------------------------------

test("the command line enables Remote, pairs and approves a device, delivers an event and forgets the device", async (t) => {
  const home = temporary(t);
  const probe = net.createServer();
  await new Promise((resolve) => probe.listen(0, "127.0.0.1", resolve));
  const port = probe.address().port;
  await new Promise((resolve) => probe.close(resolve));
  const env = { ...process.env, SNAP_HOME: home, SNAP_REMOTE_TEST_BIND: "127.0.0.1" };
  const run = (...args) => execFileSync(process.execPath, [cli, "remote", ...args], { env }).toString();
  assert.match(run("status"), /Remote: OFF/);
  assert.match(run("enable", "--port", String(port)), /Remote is ON/);
  assert.match(run("status"), /Remote: ON/);
  assert.throws(() => run("enable", "--port", "80"), /Usage/);
  const child = spawn(process.execPath, [cli, "remote", "serve"], { env, stdio: ["ignore", "pipe", "pipe"] });
  let output = "";
  child.stdout.on("data", (chunk) => { output += chunk; });
  child.stderr.on("data", (chunk) => { output += chunk; });
  t.after(() => child.kill("SIGTERM"));
  const store = new RemoteStore(path.join(home, "data", "remote"));
  await until(() => { try { return store.readJson("status.json", null)?.state === "listening"; } catch { return false; } }, 10000);
  assert.match(run("status"), /Gateway: listening on 127\.0\.0\.1/);
  const fingerprint = store.identity().fingerprint;

  const pairText = run("pair-start");
  const code = pairText.match(/Pairing code: ([A-Z0-9]{4}-[A-Z0-9]{4})/)[1];
  assert.match(pairText, new RegExp(shortFingerprint(fingerprint)));
  assert.throws(() => run("pair-start"), (error) => /already active/.test(String(error.stderr)));
  const keys = P.generateDeviceKeys();
  const paired = await request(port, { method: "POST", url: "/v1/pair", body: JSON.stringify({ publicKey: keys.publicKey, nickname: "Pro laptop",
    hostname: "pro.local", os: "macOS", clientVersion: "1.2.0", protocol_min: 1, protocol_max: 1,
    proof: P.pairingProof(code, fingerprint, keys.publicKey) }) });
  assert.equal(paired.status, 202);
  assert.equal(paired.fingerprint, fingerprint);
  const requestId = paired.json().request_id;
  assert.match(run("pending"), /Pro laptop \(pro\.local, macOS/);
  run("approve", requestId.slice(0, 8));
  const approved = await request(port, { method: "POST", url: "/v1/pair/status", body: JSON.stringify({ request_id: requestId }) });
  assert.equal(approved.json().status, "approved");
  const device = { id: approved.json().device_id, privateKey: keys.privateKey };
  assert.match(run("devices"), /Pro laptop/);

  const sign = (url) => {
    const time = String(Math.floor(Date.now() / 1000));
    const nonce = crypto.randomBytes(16).toString("base64url");
    return { "x-device": device.id, "x-time": time, "x-nonce": nonce,
      "x-signature": P.signRequest(device.privateKey, { method: "GET", path: url, time, nonce, body: "", fingerprint }) };
  };
  const frames = [];
  let closed = false;
  const req = https.request({ host: "127.0.0.1", port, path: "/v1/events", rejectUnauthorized: false, headers: sign("/v1/events") }, (res) => {
    res.setEncoding("utf8");
    res.on("data", (chunk) => frames.push(chunk));
    res.on("close", () => { closed = true; });
  });
  req.on("error", () => { closed = true; });
  req.end();
  t.after(() => req.destroy());
  await until(() => frames.join("").includes("event: hello"));

  const config = validateConfig({ targets: [{ uuid: targetUuid, displayName: "Avery", confirmed: true, enabled: true }] });
  const publish = createPublisher({ config, dataDir: path.join(home, "data") });
  const targetId = store.targetId(targetUuid);
  publish({ record_type: "event", observed_at: "2026-01-01T12:00:00.000Z", event_type: "missed_call", is_target: true, identity_basis: "uuid-candidate",
    nonce: crypto.randomUUID() }, config.targets[0]);
  await until(() => frames.join("").includes("event: event"));
  const delivered = JSON.parse(frames.join("").split("event: event\ndata: ")[1].split("\n")[0]);
  assert.equal(delivered.event, "missed_call");
  assert.equal(delivered.target, targetId);
  assert.equal(JSON.stringify(delivered).includes("Avery"), false);

  run("forget", device.id.slice(0, 8));
  await until(() => closed, 6000);
  const afterForget = await request(port, { url: "/v1/summary", headers: sign("/v1/summary") });
  assert.equal(afterForget.status, 401);
  run("pair-start");
  assert.match(run("status"), /Pairing code active: yes/);
  run("disable");
  assert.match(run("status"), /Pairing code active: no/);
  await until(() => store.readJson("status.json", null)?.state === "disabled", 10000);
  child.kill("SIGTERM");
  await until(() => child.exitCode !== null || child.signalCode !== null);
  for (const secret of [code, code.replace("-", ""), device.id, keys.publicKey, "Pro laptop", "pro.local", "Avery", targetUuid]) {
    assert.equal(output.includes(secret), false, "gateway output must not contain secrets");
  }
});

test("the snapshot command gives the Remote Devices screen one JSON document and pair-cancel clears the code", (t) => {
  const home = temporary(t);
  fs.writeFileSync(path.join(home, "config.json"), JSON.stringify(
    { targets: [{ uuid: targetUuid, displayName: "Avery", confirmed: true, enabled: true }] }), { mode: 0o600 });
  const env = { ...process.env, SNAP_HOME: home, SNAP_REMOTE_TEST_BIND: "127.0.0.1" };
  const run = (...args) => execFileSync(process.execPath, [cli, "remote", ...args], { env }).toString();
  const snapshot = () => JSON.parse(run("snapshot"));

  const off = snapshot();
  assert.equal(off.version, 1);
  assert.equal(off.enabled, false);
  assert.equal(off.pairing, null);
  assert.deepEqual(off.targets, []);

  run("enable", "--port", "47999");
  const on = snapshot();
  assert.equal(on.enabled, true);
  assert.equal(on.port, 47999);
  assert.match(on.fingerprint, /^[0-9a-f]{4}( [0-9a-f]{4}){5}$|^[0-9a-f]{4}(-[0-9a-f]{4}){5}$|^[0-9a-f ]{20,}$/);
  assert.equal(on.targets.length, 1);
  assert.match(on.targets[0].id, /^[0-9a-f]{32}$/);
  assert.equal(on.targets[0].nickname, null);
  assert.equal("label" in on.targets[0], false);

  fs.mkdirSync(path.join(home, "data"), { recursive: true });
  const contacts = new Contacts(path.join(home, "data", "contacts.sqlite"));
  contacts.observe(targetUuid, "Avery");
  assert.equal(snapshot().targets[0].nickname, null, "the Snapchat name is never used");
  contacts.nicknameCurrent(targetUuid, "Work friend");
  assert.equal(snapshot().targets[0].nickname, "Work friend");
  contacts.nicknameCurrent(targetUuid, "Work pal");
  assert.equal(snapshot().targets[0].nickname, "Work pal", "a renamed person follows at once");
  assert.match(run("targets"), /nickname sent: Work pal/);
  contacts.close();

  const store = new RemoteStore(path.join(home, "data", "remote"));
  store.setLabel(on.targets[0].id, "Old label");
  assert.match(run("label", on.targets[0].id, "New label"), /no longer set here/);
  assert.equal(store.stateOrOff().labels[on.targets[0].id], "Old label", "the retired command does not save");
  assert.match(run("label", on.targets[0].id), /Old label removed/);
  assert.equal(store.stateOrOff().labels[on.targets[0].id], undefined);
  assert.equal(JSON.stringify(snapshot()).includes("Old label"), false);

  const code = run("pair-start").match(/Pairing code: ([A-Z0-9]{4}-[A-Z0-9]{4})/)[1];
  const paired = snapshot().pairing;
  assert.equal(paired.code, code);
  assert.ok(Date.parse(paired.expires_at) > Date.now());
  assert.match(run("pair-cancel"), /No pairing code is active/);
  assert.equal(snapshot().pairing, null);

  run("disable");
  const disabled = snapshot();
  assert.equal(disabled.enabled, false);
  assert.equal(disabled.pairing, null);
  assert.equal(JSON.stringify(disabled).includes(targetUuid), false);
});
