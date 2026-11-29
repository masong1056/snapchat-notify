"use strict";

const MonitorStorage = {
  async load() {
    const data = await chrome.storage.local.get(["records", "target", "observedUuids", "diagnostic"]);
    return {
      records: Array.isArray(data.records) ? data.records : [],
      target: typeof data.target === "string" ? data.target : "",
      observedUuids: Array.isArray(data.observedUuids) ? data.observedUuids : [],
      diagnostic: data.diagnostic === true
    };
  },
  async save(data) {
    await chrome.storage.local.set(data);
  }
};
