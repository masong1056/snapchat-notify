"use strict";

const { sanitized } = require("./history");

function machineStatus(status) {
  const event = sanitized(status.last_event);
  const trigger = sanitized(status.last_trigger);
  const health = sanitized({ record_type: "health", ...status.last_connection_health });
  return {
    schema_version: 1,
    connection: status.connection,
    reason: status.reason,
    last_healthy_at: status.last_healthy_at,
    gap_started_at: status.gap_started_at,
    gap_duration_ms: status.gap_duration_ms,
    last_gap_duration_ms: status.last_gap_duration_ms,
    signed_in: "unknown",
    watcher_lock_present: status.watcher_lock_present,
    last_connection_health: health && ["cdp-connected", "disconnected", "watcher-stopped"].includes(health.health) ?
      { observed_at: health.observed_at, health: health.health } : null,
    last_event: event?.record_type === "event" ? {
      observed_at: event.observed_at, event_type: event.event_type, is_target: event.is_target,
      identity_basis: event.identity_basis, confidence: event.confidence, hook: event.hook
    } : null,
    last_trigger: trigger?.record_type === "trigger" ? {
      observed_at: trigger.observed_at, event_type: trigger.event_type, trigger_kind: trigger.trigger_kind,
      status: trigger.status, exit_code: trigger.exit_code, duration_ms: trigger.duration_ms
    } : null
  };
}

module.exports = { machineStatus };
