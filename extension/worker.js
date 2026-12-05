"use strict";
importScripts("core.js", "storage.js");

const LIMIT = 2000;
const HEALTH = new Set(["content-started", "baseline-taken", "page-refresh", "page-hidden-gap", "page-visible-gap", "delivery-failure-gap"]);
let queue = Promise.resolve();

function serialized(operation) {
  const result = queue.then(operation);
  queue = result.catch(() => {});
  return result;
}

function healthRecord(health) {
  return { record_type: "health", observed_at: new Date().toISOString(), health };
}

function appPage(sender) {
  return sender.id === chrome.runtime.id && sender.url === chrome.runtime.getURL("popup.html");
}

function chatPage(sender) {
  if (sender.id !== chrome.runtime.id || sender.frameId !== 0 || !sender.tab || !sender.url) return false;
  try {
    const url = new URL(sender.url);
    return url.origin === "https://www.snapchat.com" &&
      (url.pathname === "/web" || url.pathname.startsWith("/web/"));
  } catch {
    return false;
  }
}

async function initialize() {
  const data = await MonitorStorage.load();
  data.records.push(healthRecord("service-worker-started"), healthRecord("possible-observation-gap"));
  await MonitorStorage.save({ records: data.records.slice(-LIMIT) });
}

serialized(initialize).catch(() => console.error("Chat list monitor could not record worker startup."));

async function handle(message, sender) {
  if (!message || typeof message.kind !== "string") throw new Error("Invalid request");
  if (chatPage(sender)) {
    const data = await MonitorStorage.load();
    if (message.kind === "health" && HEALTH.has(message.health)) {
      data.records.push(healthRecord(message.health));
    } else if (message.kind === "rows" && Array.isArray(message.uuids) && Array.isArray(message.events) &&
      Array.isArray(message.restored) && message.restored.every((uuid) => SnapMonitor.normalizeUuid(uuid) === uuid) &&
      message.uuids.every((uuid) => SnapMonitor.normalizeUuid(uuid) === uuid) &&
      message.events.every(SnapMonitor.validEvent)) {
      data.observedUuids = [...new Set([...data.observedUuids, ...message.uuids])].slice(-LIMIT);
      data.records = SnapMonitor.appendUnique(data.records, message.events, data.target, data.diagnostic);
      for (const uuid of message.restored) data.records.push({ ...healthRecord("state-restored"), contact_uuid: uuid });
    } else {
      throw new Error("Invalid observation");
    }
    await MonitorStorage.save({ records: data.records.slice(-LIMIT), observedUuids: data.observedUuids });
    return {};
  }
  if (appPage(sender)) {
    if (message.kind === "get") return MonitorStorage.load();
    if (message.kind === "set-target") {
      const target = message.target === "" ? "" : SnapMonitor.normalizeUuid(message.target);
      if (target === null) throw new Error("Enter a valid UUID or leave it blank.");
      await MonitorStorage.save({ target });
      return {};
    }
    if (message.kind === "clear-log") {
      await MonitorStorage.save({ records: [] });
      return {};
    }
    if (message.kind === "set-diagnostic" && typeof message.enabled === "boolean") {
      const data = await MonitorStorage.load();
      const records = data.records.map(({ diagnostic_label, ...record }) => record);
      await MonitorStorage.save({ diagnostic: message.enabled, ...(message.enabled ? {} : { records }) });
      return {};
    }
  }
  throw new Error("Unauthorized request");
}

chrome.runtime.onMessage.addListener((message, sender, sendResponse) => {
  serialized(() => handle(message, sender))
    .then((data) => sendResponse({ ok: true, data }))
    .catch((error) => {
      console.error("Chat list monitor request failed.");
      sendResponse({ ok: false, error: error.message === "Enter a valid UUID or leave it blank." ? error.message : "Could not save or retrieve monitor data." });
    });
  return true;
});
