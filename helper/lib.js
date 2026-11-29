"use strict";

const fs = require("node:fs");
const path = require("node:path");
const crypto = require("node:crypto");

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const HOSTS = new Set(["www.snapchat.com", "web.snapchat.com"]);
const TYPES = new Set(["page", "service_worker"]);

function allowedTarget(info) {
  if (!info || !TYPES.has(info.type)) return false;
  try {
    const url = new URL(info.url);
    return url.protocol === "https:" && HOSTS.has(url.hostname) && !url.username && !url.password && !url.port;
  } catch {
    return false;
  }
}

function allowedOrigin(origin) {
  try {
    const url = new URL(origin);
    return url.protocol === "https:" && HOSTS.has(url.hostname) && !url.port && !url.username && !url.password;
  } catch {
    return false;
  }
}

function debugWebSocket(value) {
  let url;
  try { url = new URL(value); } catch { throw new Error("Refusing malformed debugging endpoint."); }
  if (url.protocol !== "ws:" || url.hostname !== "127.0.0.1" || url.port !== "9222" ||
      url.username || url.password || url.search || url.hash || !url.pathname.startsWith("/devtools/browser/")) {
    throw new Error("Refusing non-loopback or unexpected debugging endpoint.");
  }
  return url.href;
}

function loadConfig(filename) {
  const contents = fs.readFileSync(filename, "utf8");
  let config;
  try { config = JSON.parse(contents); } catch { throw new Error("Cannot parse helper/config.json; expected JSON."); }
  if (!config || typeof config !== "object" || Array.isArray(config)) throw new Error("Invalid helper/config.json.");
  const uuid = typeof config.targetUuid === "string" ? config.targetUuid.trim().toLowerCase() : "";
  const name = typeof config.targetName === "string" ? config.targetName.trim() : "";
  if ((uuid && !UUID.test(uuid)) || (!uuid && !name)) {
    throw new Error("Set a valid targetUuid or targetName in helper/config.json.");
  }
  return { targetUuid: uuid, targetName: name };
}

function classify(body) {
  const text = typeof body === "string" ? body.trim().replace(/\s+/g, " ").toLowerCase().replace(/[.\u2026\s]+$/u, "") : "";
  const labels = {
    "sent you a chat": "chat",
    "sent you a snap": "snap",
    "calling": "calling",
    "missed call": "missed_call",
    "typing": "typing"
  };
  return Object.hasOwn(labels, text) ? labels[text] : "unrecognized";
}

function matchTarget(payload, config) {
  const ids = Array.isArray(payload.uuids) ? payload.uuids.filter((id) => typeof id === "string" && UUID.test(id)).map((id) => id.toLowerCase()) : [];
  if (ids.length && config.targetUuid) return { is_target: ids.includes(config.targetUuid), identity_basis: "uuid-candidate" };
  if (config.targetName && typeof payload.title === "string" && payload.title.trim().toLowerCase() === config.targetName.toLowerCase()) {
    return { is_target: true, identity_basis: "display-name" };
  }
  return { is_target: false, identity_basis: "unconfirmed" };
}

function shape(payload) {
  const allowed = new Set(["title", "body", "tag", "data", "icon", "badge", "dir", "lang", "renotify", "requireInteraction", "silent", "timestamp", "vibrate", "actions", "image"]);
  const output = {};
  if (!payload.shape || typeof payload.shape !== "object" || Array.isArray(payload.shape)) return output;
  for (const [key, value] of Object.entries(payload.shape)) {
    if (!allowed.has(key) || !value || typeof value !== "object") continue;
    if (!["string", "number", "boolean", "object", "undefined", "null", "array"].includes(value.type)) continue;
    output[key] = { type: value.type };
    if (Number.isSafeInteger(value.length) && value.length >= 0 && value.length <= 1000000) output[key].length = value.length;
  }
  return output;
}

function notificationRecords(payload, config, options, now = new Date().toISOString(), nonce = crypto.randomUUID()) {
  if (!payload || !["page-notification", "page-show-notification", "worker-show-notification"].includes(payload.hook)) return null;
  const record = {
    record_type: "event", observed_at: now, event_type: classify(payload.body),
    ...matchTarget(payload, config), source: "cdp-notification", confidence: "hook-observed",
    nonce, hook: payload.hook
  };
  if (options.discovery) record.shape = shape(payload);
  const raw = options.raw ? {
    record_type: "raw-notification", observed_at: now, nonce,
    title: typeof payload.title === "string" ? payload.title.slice(0, 512) : null,
    body: typeof payload.body === "string" ? payload.body.slice(0, 512) : null
  } : null;
  return { record, raw };
}

function appendJsonl(filename, record) {
  const directory = path.dirname(filename);
  fs.mkdirSync(directory, { recursive: true, mode: 0o700 });
  fs.chmodSync(directory, 0o700);
  const fd = fs.openSync(filename, "a", 0o600);
  try {
    fs.fchmodSync(fd, 0o600);
    fs.writeFileSync(fd, `${JSON.stringify(record)}\n`, "utf8");
  } finally {
    fs.closeSync(fd);
  }
}

module.exports = { allowedTarget, allowedOrigin, debugWebSocket, loadConfig, classify, matchTarget, shape, notificationRecords, appendJsonl };
