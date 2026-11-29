(function (root) {
  "use strict";

  const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
  const LABELS = Object.freeze({
    "New Chat": "chat",
    "New Snap": "snap",
    "New chats and snaps": "chat_and_snap",
    "Calling": "calling",
    "Missed call": "missed_call",
    "Received": "viewed"
  });
  const TYPES = new Set([...Object.values(LABELS), "unrecognized"]);

  function normalizeUuid(value) {
    return typeof value === "string" && UUID.test(value) ? value.toLowerCase() : null;
  }

  function classifyStatus(value) {
    return Object.hasOwn(LABELS, value) ? LABELS[value] : "unrecognized";
  }

  function parseRow(row) {
    const labelled = row.getAttribute("aria-labelledby");
    if (!labelled) return null;
    const ids = labelled.trim().split(/\s+/);
    const title = ids.find((id) => id.startsWith("title-"));
    const status = ids.find((id) => id.startsWith("status-"));
    const uuid = title && normalizeUuid(title.slice(6));
    if (!uuid || !status || normalizeUuid(status.slice(7)) !== uuid) return null;
    const titleElement = row.querySelector(`[id="${title}"]`);
    const statusElement = row.querySelector(`[id="${status}"]`);
    const time = row.querySelector("time[datetime]");
    if (!titleElement || !statusElement || !time) return null;
    const rawTime = time.getAttribute("datetime");
    if (!rawTime || !/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:\d{2})$/.test(rawTime)) return null;
    const parsed = Date.parse(rawTime);
    if (!Number.isFinite(parsed)) return null;
    return { uuid, status: classifyStatus(statusElement.textContent.trim()), datetime: new Date(parsed).toISOString() };
  }

  function dedupKey(row) {
    return `${row.uuid}|${row.status}|${row.datetime}`;
  }

  function eventForChange(previous, current, observedAt) {
    if (!previous || dedupKey(previous) === dedupKey(current)) return null;
    let type = current.status;
    let confidence = type === "unrecognized" ? "unknown" : "observed-label";
    if (type === "chat_and_snap" && previous.status === "chat") {
      type = "snap";
      confidence = "inferred";
    } else if (type === "chat_and_snap" && previous.status === "snap") {
      type = "chat";
      confidence = "inferred";
    }
    return {
      observed_at: observedAt,
      contact_uuid: current.uuid,
      event_type: type,
      source: "chat-list-row",
      confidence,
      dedup_key: dedupKey(current),
      status: "new"
    };
  }

  function diffRows(previousRows, rows, observedAt) {
    const next = new Map(previousRows);
    const events = [];
    for (const row of rows) {
      const event = eventForChange(next.get(row.uuid), row, observedAt);
      if (event) events.push(event);
      next.set(row.uuid, row);
    }
    return { state: next, events };
  }

  function validEvent(event) {
    if (!event || !normalizeUuid(event.contact_uuid) || event.contact_uuid !== normalizeUuid(event.contact_uuid)) return false;
    if (!TYPES.has(event.event_type) || event.source !== "chat-list-row" || event.status !== "new") return false;
    if (!["observed-label", "inferred", "unknown"].includes(event.confidence)) return false;
    if (typeof event.observed_at !== "string" || !Number.isFinite(Date.parse(event.observed_at)) ||
        new Date(event.observed_at).toISOString() !== event.observed_at) return false;
    if (typeof event.dedup_key !== "string") return false;
    const parts = event.dedup_key.split("|");
    if (parts.length !== 3 || parts[0] !== event.contact_uuid || !TYPES.has(parts[1])) return false;
    if (!Number.isFinite(Date.parse(parts[2])) || new Date(parts[2]).toISOString() !== parts[2]) return false;
    return true;
  }

  function isTarget(uuid, target) {
    return !!normalizeUuid(uuid) && normalizeUuid(uuid) === normalizeUuid(target);
  }

  function appendUnique(records, events, target) {
    const result = records.slice();
    const keys = new Set(records.filter((record) => record.record_type === "event").map((record) => record.dedup_key));
    for (const event of events) {
      if (keys.has(event.dedup_key)) continue;
      keys.add(event.dedup_key);
      result.push({
        record_type: "event",
        observed_at: event.observed_at,
        contact_uuid: event.contact_uuid,
        is_target: isTarget(event.contact_uuid, target),
        event_type: event.event_type,
        source: "chat-list-row",
        confidence: event.confidence,
        dedup_key: event.dedup_key,
        status: "new"
      });
    }
    return result;
  }

  const api = { normalizeUuid, classifyStatus, parseRow, dedupKey, eventForChange, diffRows, validEvent, isTarget, appendUnique };
  if (typeof module !== "undefined" && module.exports) module.exports = api;
  else root.SnapMonitor = api;
})(globalThis);
