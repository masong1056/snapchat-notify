"use strict";

const crypto = require("node:crypto");

const PRODUCT = "snapchat-notify";
const PROTOCOL_MIN = 1;
const PROTOCOL_MAX = 1;
const DEFAULT_PORT = 47631;
// Chat, Snap, calling and missed call only. typing and unrecognized are never forwarded.
const FORWARDABLE = ["chat", "snap", "calling", "missed_call"];
const LIMITS = Object.freeze({
  body: 16 * 1024, headers: 8 * 1024, devices: 20, pending: 5, pairSeconds: 300, pairAttempts: 5,
  skewSeconds: 120, nonceSeconds: 300, authFailures: 10, authWindowMs: 60000, heartbeatMs: 15000,
  eventBurst: 10, eventWindowMs: 10000
});
// No ambiguous characters (I, L, O, 0, 1): 31 symbols, 8 characters, about 39.6 bits.
const CODE_ALPHABET = "ABCDEFGHJKMNPQRSTUVWXYZ23456789";
const PBKDF2_ROUNDS = 200000;
const SPKI_ED25519_PREFIX = Buffer.from("302a300506032b6570032100", "hex");

const b64u = (buffer) => Buffer.from(buffer).toString("base64url");
const sha256hex = (value) => crypto.createHash("sha256").update(value).digest("hex");

function generateCode() {
  let code = "";
  for (let index = 0; index < 8; index++) code += CODE_ALPHABET[crypto.randomInt(CODE_ALPHABET.length)];
  return code;
}

const normalizeCode = (code) => String(code).toUpperCase().replace(/[\s-]/g, "");
const validCode = (code) => typeof code === "string" && /^[A-Z2-9]{8}$/.test(normalizeCode(code)) &&
  [...normalizeCode(code)].every((char) => CODE_ALPHABET.includes(char));
const displayCode = (code) => `${code.slice(0, 4)}-${code.slice(4)}`;

// The code never leaves the device. It is stretched, then keyed over the client's public key and the
// fingerprint of the server certificate the client actually saw, so a man in the middle with another
// certificate produces a proof the real server rejects.
function pairingProof(code, fingerprint, publicKey) {
  const key = crypto.pbkdf2Sync(normalizeCode(code), `snapchat-notify-pair-v1|${fingerprint}`, PBKDF2_ROUNDS, 32, "sha256");
  return crypto.createHmac("sha256", key).update(`pair|${publicKey}`).digest("hex");
}

const safeEqual = (a, b) => typeof a === "string" && typeof b === "string" && a.length === b.length &&
  crypto.timingSafeEqual(Buffer.from(a), Buffer.from(b));

function signingString({ method, path, time, nonce, body = "", fingerprint }) {
  return `snapchat-notify-remote-v1\n${method}\n${path}\n${time}\n${nonce}\n${sha256hex(body)}\n${fingerprint}`;
}

function publicKeyObject(rawBase64url) {
  const raw = Buffer.from(rawBase64url, "base64url");
  if (raw.length !== 32 || b64u(raw) !== rawBase64url) throw new Error("Invalid public key.");
  return crypto.createPublicKey({ key: Buffer.concat([SPKI_ED25519_PREFIX, raw]), format: "der", type: "spki" });
}

function verifySignature(publicKey, parts, signature) {
  try {
    const raw = Buffer.from(signature, "base64url");
    if (raw.length !== 64 || b64u(raw) !== signature) return false;
    return crypto.verify(null, Buffer.from(signingString(parts)), publicKeyObject(publicKey), raw);
  } catch { return false; }
}

// Used by tests and by future clients written in Node.
function signRequest(privateKey, parts) {
  return b64u(crypto.sign(null, Buffer.from(signingString(parts)), privateKey));
}

function generateDeviceKeys() {
  const { publicKey, privateKey } = crypto.generateKeyPairSync("ed25519");
  return { privateKey, publicKey: b64u(publicKey.export({ type: "spki", format: "der" }).subarray(-32)) };
}

// Highest common protocol, or a failure that tells the client which side must update.
function negotiate(clientMin, clientMax, serverMin = PROTOCOL_MIN, serverMax = PROTOCOL_MAX) {
  if (![clientMin, clientMax].every((value) => Number.isInteger(value) && value >= 1 && value <= 1000) || clientMin > clientMax) {
    return { ok: false, error: "bad-protocol", status: 400 };
  }
  if (clientMax < serverMin) return { ok: false, error: "upgrade-required", status: 426 };
  if (clientMin > serverMax) return { ok: false, error: "server-update-required", status: 409 };
  return { ok: true, version: Math.min(clientMax, serverMax) };
}

const hello = () => ({ product: PRODUCT, protocol_min: PROTOCOL_MIN, protocol_max: PROTOCOL_MAX, capabilities: [] });

module.exports = {
  PRODUCT, PROTOCOL_MIN, PROTOCOL_MAX, DEFAULT_PORT, FORWARDABLE, LIMITS, CODE_ALPHABET,
  generateCode, normalizeCode, validCode, displayCode, pairingProof, safeEqual, signingString,
  verifySignature, signRequest, generateDeviceKeys, publicKeyObject, negotiate, hello, sha256hex, b64u
};
