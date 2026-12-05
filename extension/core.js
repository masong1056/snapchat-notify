(function (root) {
  "use strict";

  const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
  const LABELS = Object.freeze({
    "new chat": "chat",
    "new chats": "chat",
    "new snap": "snap",
    "new snaps": "snap",
    "new chat and snap": "chat_and_snap",
    "new chat and snaps": "chat_and_snap",
    "new chats and snap": "chat_and_snap",
    "new chats and snaps": "chat_and_snap",
    "calling": "calling",
    "missed call": "missed_call",
    "missed calls": "missed_call",
    "received": "viewed"
  });
  const TYPES = new Set([...Object.values(LABELS), "unrecognized"]);

  function normalizeUuid(value) {
    return typeof value === "string" && UUID.test(value) ? value.toLowerCase() : null;
  }

  function normalizeStatus(value) {
    return value.trim().replace(/\s+/g, " ").toLowerCase().replace(/[.\u2026\s]+$/u, "");
  }

  function classifyStatus(value) {
    const normalized = normalizeStatus(value);
    return Object.hasOwn(LABELS, normalized) ? LABELS[normalized] : "unrecognized";
  }

  async function parseRow(row, fingerprint, diagnostic = false) {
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
    if (!titleElement || !statusElement) return null;
    let datetime = null;
    if (time) {
      const rawTime = time.getAttribute("datetime");
      if (!rawTime || !/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:\d{2})$/.test(rawTime)) return null;
      const parsed = Date.parse(rawTime);
      if (!Number.isFinite(parsed)) return null;
      datetime = new Date(parsed).toISOString();
    }
    const text = statusElement.textContent;
    const classification = classifyStatus(text);
    const result = { uuid, status: classification, datetime };
    if (classification === "unrecognized") {
      result.unknownFingerprint = await fingerprint(normalizeStatus(text));
      if (diagnostic) result.diagnostic_label = text.slice(0, 40);
    }
    return result;
  }

  function dedupKey(row, token) {
    const base = `${row.uuid}|${row.status}|${row.datetime ?? "unknown"}`;
    return token === undefined ? base : `${base}|${token}`;
  }

  function eventForChange(previous, current, observedAt, newToken) {
    if (!previous) return null;
    const statusChanged = previous.status !== current.status ||
      (current.status === "unrecognized" && previous.unknownFingerprint !== current.unknownFingerprint);
    const datetimeChanged = previous.datetime !== null && current.datetime !== null &&
      previous.datetime !== current.datetime;
    if (!statusChanged && !datetimeChanged) return null;
    let type = current.status;
    let confidence = type === "unrecognized" ? "unknown" : "observed-label";
    if (type === "chat_and_snap" && previous.status === "chat") {
      type = "snap";
      confidence = "inferred";
    } else if (type === "chat_and_snap" && previous.status === "snap") {
      type = "chat";
      confidence = "inferred";
    }
    const event = {
      observed_at: observedAt,
      contact_uuid: current.uuid,
      event_type: type,
      source: "chat-list-row",
      confidence,
      dedup_key: dedupKey(current, statusChanged ? newToken() : undefined),
      status_changed: statusChanged,
      datetime_changed: datetimeChanged,
      status: "new"
    };
    if (type === "unrecognized" && typeof current.diagnostic_label === "string") {
      event.diagnostic_label = current.diagnostic_label;
    }
    return event;
  }

  function transient(row) {
    return row.status === "calling" || row.status === "unrecognized";
  }

  function diffRows(previousRows, rows, observedAt, newToken) {
    const next = new Map(previousRows);
    const events = [];
    const restored = [];
    for (const row of rows) {
      const previous = next.get(row.uuid);
      const current = { ...row, datetime: row.datetime ?? previous?.datetime ?? null };
      if (previous && transient(current)) {
        current.resumeState = transient(previous) ? previous.resumeState : { status: previous.status, datetime: previous.datetime };
      }
      const resume = previous?.resumeState;
      const isRestored = previous && transient(previous) && !transient(current) && resume &&
        resume.status === current.status && resume.datetime === current.datetime;
      const event = isRestored ? null : eventForChange(previous, current, observedAt, newToken);
      if (event) events.push(event);
      if (isRestored) restored.push(row.uuid);
      delete current.diagnostic_label;
      next.set(row.uuid, current);
    }
    return { state: next, events, restored };
  }

  function validEvent(event) {
    if (!event || !normalizeUuid(event.contact_uuid) || event.contact_uuid !== normalizeUuid(event.contact_uuid)) return false;
    if (!TYPES.has(event.event_type) || event.source !== "chat-list-row" || event.status !== "new") return false;
    if (!["observed-label", "inferred", "unknown"].includes(event.confidence)) return false;
    if (typeof event.status_changed !== "boolean" || typeof event.datetime_changed !== "boolean" ||
        (!event.status_changed && !event.datetime_changed)) return false;
    if (typeof event.observed_at !== "string" || !Number.isFinite(Date.parse(event.observed_at)) ||
        new Date(event.observed_at).toISOString() !== event.observed_at) return false;
    if (typeof event.dedup_key !== "string") return false;
    const parts = event.dedup_key.split("|");
    if (parts[0] !== event.contact_uuid || !TYPES.has(parts[1])) return false;
    if (event.status_changed ? parts.length !== 4 || normalizeUuid(parts[3]) !== parts[3] : parts.length !== 3) return false;
    if (parts[2] !== "unknown" && (!Number.isFinite(Date.parse(parts[2])) || new Date(parts[2]).toISOString() !== parts[2])) return false;
    if (event.diagnostic_label !== undefined &&
        (event.event_type !== "unrecognized" || typeof event.diagnostic_label !== "string" || event.diagnostic_label.length > 40)) return false;
    return true;
  }

  function isTarget(uuid, target) {
    return !!normalizeUuid(uuid) && normalizeUuid(uuid) === normalizeUuid(target);
  }

  function appendUnique(records, events, target, diagnostic = false) {
    const result = records.slice();
    const keys = new Set(records.filter((record) => record.record_type === "event").map((record) => record.dedup_key));
    for (const event of events) {
      if (keys.has(event.dedup_key)) continue;
      keys.add(event.dedup_key);
      const record = {
        record_type: "event",
        observed_at: event.observed_at,
        contact_uuid: event.contact_uuid,
        is_target: isTarget(event.contact_uuid, target),
        event_type: event.event_type,
        source: "chat-list-row",
        confidence: event.confidence,
        dedup_key: event.dedup_key,
        status_changed: event.status_changed,
        datetime_changed: event.datetime_changed,
        status: "new"
      };
      if (diagnostic && typeof event.diagnostic_label === "string") record.diagnostic_label = event.diagnostic_label;
      result.push(record);
    }
    return result;
  }

  const api = { normalizeUuid, classifyStatus, parseRow, dedupKey, eventForChange, diffRows, validEvent, isTarget, appendUnique };
  if (typeof module !== "undefined" && module.exports) module.exports = api;
  else root.SnapMonitor = api;
})(globalThis);
