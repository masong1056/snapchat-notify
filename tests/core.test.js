"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const core = require("../extension/core.js");

const a = "08a90cb8-21a9-5c6a-ac01-951f7277f002";
const b = "08a90cb8-21a9-5c6a-ac01-951f7277f003";
const t1 = "2026-01-01T10:00:00.000Z";
const t2 = "2026-01-01T10:01:00.000Z";
const t3 = "2026-01-01T10:02:00.000Z";
const row = (uuid, status, datetime) => ({ uuid, status, datetime });

function fakeRow({ title = a, status = a, text = "New Chat", datetime = t1 } = {}) {
  const elements = {
    [`[id="title-${title}"]`]: {},
    [`[id="status-${status}"]`]: { textContent: text },
    "time[datetime]": { getAttribute: () => datetime }
  };
  return {
    getAttribute: () => `title-${title} comma1 status-${status}`,
    querySelector: (selector) => elements[selector] || null
  };
}

test("parses only matching UUIDs, status and valid time", () => {
  assert.deepEqual(core.parseRow(fakeRow()), row(a, "chat", t1));
  assert.equal(core.parseRow(fakeRow({ status: b })), null);
  assert.equal(core.parseRow(fakeRow({ datetime: "not a date" })), null);
  assert.equal(core.parseRow(fakeRow({ title: "not-a-uuid" })), null);
  assert.deepEqual(core.parseRow(fakeRow({ text: "private message preview" })), row(a, "unrecognized", t1));
});

test("allowlist classifies observed labels and discards unknown text", () => {
  const cases = { "New Chat": "chat", "New Snap": "snap", "New chats and snaps": "chat_and_snap", Calling: "calling", "Missed call": "missed_call", Received: "viewed" };
  for (const [label, expected] of Object.entries(cases)) assert.equal(core.classifyStatus(label), expected);
  assert.equal(core.classifyStatus("secret message"), "unrecognized");
  assert.equal(core.classifyStatus("constructor"), "unrecognized");
});

test("target identity uses only a valid normalized UUID", () => {
  assert.equal(core.isTarget(a, a.toUpperCase()), true);
  assert.equal(core.isTarget(b, a), false);
  assert.equal(core.isTarget(a, ""), false);
  assert.equal(core.isTarget("bad", "bad"), false);
});

test("first observations are baseline, later changes emit for all contacts", () => {
  const baseline = core.diffRows(new Map(), [row(a, "chat", t1), row(b, "snap", t1)], t1);
  assert.deepEqual(baseline.events, []);
  const same = core.diffRows(baseline.state, [row(a, "chat", t1)], t2);
  assert.deepEqual(same.events, []);
  const changed = core.diffRows(same.state, [row(a, "chat", t2), row(b, "missed_call", t2)], t2);
  assert.equal(changed.events.length, 2);
  assert.deepEqual(changed.events.map((event) => event.event_type), ["chat", "missed_call"]);
  const records = core.appendUnique([], changed.events, a);
  assert.deepEqual(records.map((record) => record.is_target), [true, false]);
});

test("combined state is inferred from a single previous type, otherwise remains combined", () => {
  const combined = row(a, "chat_and_snap", t2);
  assert.deepEqual([core.eventForChange(row(a, "chat", t1), combined, t2).event_type, core.eventForChange(row(a, "chat", t1), combined, t2).confidence], ["snap", "inferred"]);
  assert.deepEqual([core.eventForChange(row(a, "snap", t1), combined, t2).event_type, core.eventForChange(row(a, "snap", t1), combined, t2).confidence], ["chat", "inferred"]);
  assert.deepEqual([core.eventForChange(row(a, "chat_and_snap", t1), combined, t2).event_type, core.eventForChange(row(a, "chat_and_snap", t1), combined, t2).confidence], ["chat_and_snap", "observed-label"]);
});

test("unknown event does not retain status text", () => {
  const result = core.diffRows(new Map([[a, row(a, "chat", t1)]]), [core.parseRow(fakeRow({ text: "private preview", datetime: t2 }))], t2);
  assert.equal(result.events[0].event_type, "unrecognized");
  assert.equal(result.events[0].confidence, "unknown");
  assert.equal(JSON.stringify(result).includes("private preview"), false);
  assert.equal(core.validEvent(result.events[0]), true);
});

test("deduplicates stored keys across worker restart and rebaselines page refresh", () => {
  const first = core.eventForChange(row(a, "chat", t1), row(a, "chat", t2), t2);
  const stored = JSON.parse(JSON.stringify(core.appendUnique([], [first, first], a)));
  assert.equal(stored.length, 1);
  assert.equal(core.appendUnique(stored, [first], a).length, 1);
  const refreshed = core.diffRows(new Map(), [row(a, "chat", t2)], t2);
  assert.equal(refreshed.events.length, 0);
  const later = core.diffRows(refreshed.state, [row(a, "chat", t3)], t3);
  assert.equal(core.appendUnique(stored, later.events, a).length, 2);
});

test("rejects malformed or data-bearing event keys", () => {
  const event = core.eventForChange(row(a, "chat", t1), row(a, "snap", t2), t2);
  assert.equal(core.validEvent(event), true);
  assert.equal(core.validEvent({ ...event, dedup_key: `${a}|private preview|${t2}` }), false);
  assert.equal(core.validEvent({ ...event, observed_at: "invalid" }), false);
});
