"use strict";

const fs = require("node:fs");
const path = require("node:path");

const EVENT_TYPES = Object.freeze(["chat", "snap", "calling", "missed_call", "typing", "unrecognized"]);
const SHORTCUT_INPUT_FIELDS = Object.freeze(["sender", "activity", "time"]);
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const MAX_ACTIONS = 10;
const ACTION_ID = /^[a-z0-9][a-z0-9-]{0,31}$/;

function object(value, label, keys) {
  if (!value || typeof value !== "object" || Array.isArray(value) || Object.keys(value).some((key) => !keys.includes(key))) {
    throw new Error(`Invalid ${label} configuration.`);
  }
  return value;
}

function boolean(value, fallback, label) {
  if (value === undefined) return fallback;
  if (typeof value !== "boolean") throw new Error(`${label} must be a boolean.`);
  return value;
}

function integer(value, fallback, min, max, label) {
  if (value === undefined) return fallback;
  if (!Number.isInteger(value) || value < min || value > max) throw new Error(`Invalid ${label}.`);
  return value;
}

function types(value, fallback, label) {
  if (value === undefined) return [...fallback];
  if (!Array.isArray(value) || value.some((type) => !EVENT_TYPES.includes(type)) || new Set(value).size !== value.length) {
    throw new Error(`Invalid ${label}.`);
  }
  return [...value];
}

function text(value, label, max) {
  if (value === undefined) return "";
  if (typeof value !== "string" || value.length > max || /[\u0000\r\n]/.test(value)) throw new Error(`Invalid ${label}.`);
  return value.trim();
}

// Actions are the Shortcuts and scripts that run for a person. Configs written before actions existed keep
// working: their single shortcut and script fields become two implicit actions for everyone.
function validateActions(value, people) {
  const bad = () => new Error("Invalid trigger.actions.");
  if (!Array.isArray(value) || value.length > MAX_ACTIONS) throw bad();
  const ids = new Set();
  return value.map((entry) => {
    if (!entry || typeof entry !== "object" || Array.isArray(entry) ||
        Object.keys(entry).some((key) => !["id", "label", "enabled", "kind", "shortcut", "script", "eventTypes", "person", "inputFields", "timeoutSeconds"].includes(key))) throw bad();
    try {
      const id = text(entry.id, "action id", 32);
      const label = text(entry.label, "action label", 64);
      if (!ACTION_ID.test(id) || ids.has(id) || !label) throw bad();
      ids.add(id);
      if (!["shortcut", "script"].includes(entry.kind)) throw bad();
      const shortcut = text(entry.shortcut, "action shortcut", 256);
      const script = text(entry.script, "action script", 4096);
      if (entry.kind === "shortcut" ? !shortcut || script : !script || shortcut || !path.isAbsolute(script)) throw bad();
      const eventTypes = entry.eventTypes === undefined ? null : types(entry.eventTypes, [], "action eventTypes");
      if (eventTypes && !eventTypes.length) throw bad();
      const person = text(entry.person, "action person", 36).toLowerCase();
      if (person && (!UUID.test(person) || !people.includes(person))) throw bad();
      const inputFields = entry.inputFields === undefined ? [] : entry.inputFields;
      const allowedFields = entry.kind === "script" ? ["sender"] : SHORTCUT_INPUT_FIELDS;
      if (!Array.isArray(inputFields) || inputFields.some((field) => !allowedFields.includes(field)) ||
          new Set(inputFields).size !== inputFields.length) throw bad();
      const timeoutSeconds = entry.timeoutSeconds === undefined ? null : integer(entry.timeoutSeconds, null, 1, 3600, "action timeout");
      return { id, label, enabled: boolean(entry.enabled, true, "action enabled"), kind: entry.kind, shortcut, script,
        eventTypes, person, inputFields: [...inputFields], timeoutSeconds, legacy: false };
    } catch { throw bad(); }
  });
}

function effectiveActions(trigger) {
  if (Array.isArray(trigger.actions)) return trigger.actions;
  return [
    ...(trigger.shortcut ? [{ id: "shortcut", label: "Shortcut", enabled: true, kind: "shortcut", shortcut: trigger.shortcut, script: "",
      eventTypes: null, person: "", inputFields: trigger.shortcutInputFields ?? [], timeoutSeconds: null, legacy: true }] : []),
    ...(trigger.script ? [{ id: "script", label: "Script", enabled: true, kind: "script", shortcut: "", script: trigger.script,
      eventTypes: null, person: "", inputFields: [], timeoutSeconds: null, legacy: true }] : [])
  ];
}

function validateConfig(input) {
  object(input, "root", ["targetUuid", "targetName", "confirmedTargetUuid", "targets", "history", "trigger", "monitor"]);
  const multi = input.targets !== undefined;
  if (multi && ["targetUuid", "targetName", "confirmedTargetUuid"].some((key) => Object.hasOwn(input, key))) {
    throw new Error("Invalid targets configuration.");
  }
  const targetUuid = text(input.targetUuid, "targetUuid", 36).toLowerCase();
  const targetName = text(input.targetName, "targetName", 256);
  if ((targetUuid && !UUID.test(targetUuid)) || (!multi && !targetUuid && !targetName)) {
    throw new Error("Set a valid targetUuid or targetName in helper/config.json.");
  }
  const confirmedTargetUuid = text(input.confirmedTargetUuid, "confirmedTargetUuid", 36).toLowerCase();
  if (confirmedTargetUuid && !UUID.test(confirmedTargetUuid)) throw new Error("Invalid confirmedTargetUuid.");
  let targets;
  if (multi) {
    if (!Array.isArray(input.targets) || input.targets.length > 10) throw new Error("Invalid targets configuration.");
    targets = input.targets.map((entry) => {
      object(entry, "target", ["uuid", "displayName", "confirmed", "enabled"]);
      const uuid = text(entry.uuid, "target uuid", 36).toLowerCase();
      const displayName = text(entry.displayName, "target displayName", 256);
      if (!UUID.test(uuid)) throw new Error("Invalid targets configuration.");
      return { uuid, displayName, confirmed: boolean(entry.confirmed, false, "target confirmed"),
        enabled: boolean(entry.enabled, true, "target enabled") };
    });
    if (new Set(targets.map((target) => target.uuid)).size !== targets.length) {
      throw new Error("Invalid targets configuration.");
    }
  }
  const h = object(input.history === undefined ? {} : input.history, "history", ["targetOnly", "eventTypes", "retentionDays", "jsonlAll"]);
  const t = object(input.trigger === undefined ? {} : input.trigger, "trigger", ["enabled", "dryRun", "eventTypes", "cooldownSeconds", "timeoutSeconds", "shortcut", "script", "shortcutInputFields", "actions"]);
  const m = object(input.monitor === undefined ? {} : input.monitor, "monitor", ["gapSeconds", "alerts"]);
  const a = object(m.alerts === undefined ? {} : m.alerts, "monitor.alerts", ["enabled", "dryRun", "cooldownSeconds", "timeoutSeconds"]);
  const history = {
    targetOnly: boolean(h.targetOnly, true, "history.targetOnly"),
    eventTypes: types(h.eventTypes, EVENT_TYPES, "history.eventTypes"),
    retentionDays: integer(h.retentionDays, 30, 1, 3650, "history.retentionDays"),
    jsonlAll: boolean(h.jsonlAll, true, "history.jsonlAll")
  };
  const trigger = {
    enabled: boolean(t.enabled, false, "trigger.enabled"),
    dryRun: boolean(t.dryRun, true, "trigger.dryRun"),
    eventTypes: types(t.eventTypes, ["chat", "snap", "calling", "missed_call"], "trigger.eventTypes"),
    cooldownSeconds: integer(t.cooldownSeconds, 30, 0, 86400, "trigger.cooldownSeconds"),
    timeoutSeconds: integer(t.timeoutSeconds, 30, 1, 3600, "trigger.timeoutSeconds"),
    shortcut: text(t.shortcut, "trigger.shortcut", 256),
    script: text(t.script, "trigger.script", 4096),
    shortcutInputFields: t.shortcutInputFields === undefined ? [] : t.shortcutInputFields
  };
  if (!Array.isArray(trigger.shortcutInputFields) ||
      trigger.shortcutInputFields.some((field) => !SHORTCUT_INPUT_FIELDS.includes(field)) ||
      new Set(trigger.shortcutInputFields).size !== trigger.shortcutInputFields.length) {
    throw new Error("Invalid trigger.shortcutInputFields.");
  }
  trigger.shortcutInputFields = [...trigger.shortcutInputFields];
  if (t.actions !== undefined) {
    if (trigger.shortcut || trigger.script || trigger.shortcutInputFields.length) throw new Error("Invalid trigger.actions.");
    trigger.actions = validateActions(t.actions, multi ? targets.map((target) => target.uuid) : targetUuid ? [targetUuid] : []);
  }
  const monitor = {
    gapSeconds: integer(m.gapSeconds, 120, 1, 86400, "monitor.gapSeconds"),
    alerts: {
      enabled: boolean(a.enabled, false, "monitor.alerts.enabled"),
      dryRun: boolean(a.dryRun, true, "monitor.alerts.dryRun"),
      cooldownSeconds: integer(a.cooldownSeconds, 300, 0, 86400, "monitor.alerts.cooldownSeconds"),
      timeoutSeconds: integer(a.timeoutSeconds, 10, 1, 3600, "monitor.alerts.timeoutSeconds")
    }
  };
  if (trigger.script && !path.isAbsolute(trigger.script)) throw new Error("trigger.script must be an absolute path.");
  if (trigger.enabled && ((!multi && (!targetUuid || confirmedTargetUuid !== targetUuid)) || !effectiveActions(trigger).some((action) => action.enabled))) {
    throw new Error("Enabling triggers requires matching targetUuid and confirmedTargetUuid, and a shortcut or script.");
  }
  return { targetUuid, targetName, confirmedTargetUuid, ...(multi ? { targets } : {}), history, trigger, monitor };
}

function loadConfig(filename) {
  const contents = fs.readFileSync(filename, "utf8");
  let config;
  try { config = JSON.parse(contents); } catch { throw new Error("Cannot parse helper/config.json; expected JSON."); }
  return validateConfig(config);
}

function historyAccepts(record, history) {
  return record.record_type !== "event" ||
    (history.eventTypes.includes(record.event_type) && (!history.targetOnly || record.is_target === true));
}

module.exports = { EVENT_TYPES, UUID, effectiveActions, validateConfig, loadConfig, historyAccepts };
