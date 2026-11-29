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

  function scan() {
    const rows = [];
    for (const element of document.querySelectorAll('div[role="button"][aria-labelledby]')) {
      const row = SnapMonitor.parseRow(element);
      if (row) rows.push(row);
    }
    const result = SnapMonitor.diffRows(state, rows, new Date().toISOString());
    state = result.state;
    if (!started) {
      started = true;
      health("baseline-taken");
    }
    send({ kind: "rows", uuids: rows.map((row) => row.uuid), events: result.events });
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
