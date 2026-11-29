(function () {
  "use strict";
  if (location.origin !== "https://www.snapchat.com" ||
      !(location.pathname === "/web" || location.pathname.startsWith("/web/"))) return;

  let state = new Map();
  let started = false;
  let scanTimer;
  let outbound = Promise.resolve();
  let generation = 0;
  let recoveryPending = false;
  let scanning = Promise.resolve();
  let statusKey;

  async function fingerprint(text) {
    statusKey ||= crypto.subtle.generateKey({ name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
    const signature = await crypto.subtle.sign("HMAC", await statusKey, new TextEncoder().encode(text));
    return Array.from(new Uint8Array(signature), (byte) => byte.toString(16).padStart(2, "0")).join("");
  }

  function send(message) {
    const sentGeneration = generation;
    outbound = outbound.then(async () => {
      if (sentGeneration !== generation) return;
      if (recoveryPending) {
        const recovery = await chrome.runtime.sendMessage({ kind: "health", health: "delivery-failure-gap" });
        if (!recovery || !recovery.ok) throw new Error("Monitor recovery message rejected");
        recoveryPending = false;
      }
      const response = await chrome.runtime.sendMessage(message);
      if (!response || !response.ok) throw new Error("Monitor message rejected");
    }).catch(() => {
      generation += 1;
      state = new Map();
      started = false;
      recoveryPending = true;
      console.error("Chat list monitor could not save an observation.");
    });
  }

  function health(kind) {
    send({ kind: "health", health: kind });
  }

  async function scanRows() {
    const scanGeneration = generation;
    const { diagnostic } = await chrome.storage.local.get("diagnostic");
    const rows = [];
    for (const element of document.querySelectorAll('div[role="button"][aria-labelledby]')) {
      const row = await SnapMonitor.parseRow(element, fingerprint, diagnostic === true);
      if (row) rows.push(row);
    }
    if (scanGeneration !== generation) return;
    const result = SnapMonitor.diffRows(state, rows, new Date().toISOString(), () => crypto.randomUUID());
    state = result.state;
    if (!started) {
      started = true;
      health("baseline-taken");
    }
    send({ kind: "rows", uuids: rows.map((row) => row.uuid), events: result.events, restored: result.restored });
  }

  function scan() {
    scanning = scanning.then(scanRows).catch(() => {
      generation += 1;
      state = new Map();
      started = false;
      recoveryPending = true;
      console.error("Chat list monitor could not scan observations.");
    });
  }

  function scheduleScan() {
    clearTimeout(scanTimer);
    scanTimer = setTimeout(scan, 150);
  }

  health("content-started");
  if (performance.getEntriesByType("navigation")[0]?.type === "reload") health("page-refresh");
  document.addEventListener("visibilitychange", () => {
    health(document.hidden ? "page-hidden-gap" : "page-visible-gap");
    if (!document.hidden) scheduleScan();
  });
  new MutationObserver(scheduleScan).observe(document.documentElement, {
    subtree: true, childList: true, characterData: true, attributes: true,
    attributeFilter: ["aria-labelledby", "datetime", "id"]
  });
  scan();
  setInterval(scan, 10000);
})();
