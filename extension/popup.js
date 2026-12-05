"use strict";

const target = document.getElementById("target");
const error = document.getElementById("error");
document.getElementById("version").textContent = chrome.runtime.getManifest().version;
let data = { records: [], observedUuids: [] };

async function request(message) {
  const response = await chrome.runtime.sendMessage(message);
  if (!response || !response.ok) throw new Error(response?.error || "Monitor is unavailable.");
  return response.data;
}

async function refresh() {
  try {
    data = await request({ kind: "get" });
    target.value = data.target;
    document.getElementById("diagnostic").checked = data.diagnostic;
    document.getElementById("uuids").textContent = data.observedUuids.join("\n") || "No rows observed yet.";
    document.getElementById("records").textContent = JSON.stringify(data.records.slice(-50).reverse(), null, 2);
    error.textContent = "";
  } catch (problem) {
    error.textContent = problem.message;
  }
}

function download(content, type, filename) {
  const url = URL.createObjectURL(new Blob([content], { type }));
  const link = document.createElement("a");
  link.href = url;
  link.download = filename;
  link.click();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}

document.getElementById("save").addEventListener("click", async () => {
  try {
    await request({ kind: "set-target", target: target.value.trim() });
    await refresh();
  } catch (problem) {
    error.textContent = problem.message;
  }
});
document.getElementById("refresh").addEventListener("click", refresh);
document.getElementById("diagnostic").addEventListener("change", async (event) => {
  try {
    await request({ kind: "set-diagnostic", enabled: event.target.checked });
    await refresh();
  } catch (problem) {
    error.textContent = problem.message;
    event.target.checked = !event.target.checked;
  }
});
document.getElementById("clear").addEventListener("click", () => {
  document.getElementById("confirm-clear").hidden = false;
});
document.getElementById("confirm-clear-no").addEventListener("click", () => {
  document.getElementById("confirm-clear").hidden = true;
});
document.getElementById("confirm-clear-yes").addEventListener("click", async () => {
  try {
    await request({ kind: "clear-log" });
    document.getElementById("confirm-clear").hidden = true;
    await refresh();
  } catch (problem) {
    error.textContent = problem.message;
  }
});
document.getElementById("json").addEventListener("click", async () => {
  await refresh();
  if (!error.textContent) download(JSON.stringify(data.records, null, 2), "application/json", "chat-list-log.json");
});
document.getElementById("csv").addEventListener("click", async () => {
  await refresh();
  if (error.textContent) return;
  const fields = ["record_type", "observed_at", "contact_uuid", "is_target", "event_type", "source", "confidence", "dedup_key", "status_changed", "datetime_changed", "status", "health", "diagnostic_label"];
  const quote = (value) => {
    const text = String(value ?? "");
    return `"${(/^[\s]*[=+\-@]/.test(text) ? "'" + text : text).replaceAll('"', '""')}"`;
  };
  const csv = [fields.join(","), ...data.records.map((record) => fields.map((field) => quote(record[field])).join(","))].join("\r\n");
  download(csv, "text/csv", "chat-list-log.csv");
});
refresh();
