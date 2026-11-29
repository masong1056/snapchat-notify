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
const fingerprint = async (value) => `opaque-${value.length}`;
const token = () => b;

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

test("parses only matching UUIDs, status and valid time", async () => {
  assert.deepEqual(await core.parseRow(fakeRow(), fingerprint), row(a, "chat", t1));
  assert.equal(await core.parseRow(fakeRow({ status: b }), fingerprint), null);
  assert.equal(await core.parseRow(fakeRow({ datetime: "not a date" }), fingerprint), null);
  assert.equal(await core.parseRow(fakeRow({ title: "not-a-uuid" }), fingerprint), null);
  assert.deepEqual(await core.parseRow(fakeRow({ text: "private message preview" }), fingerprint), { ...row(a, "unrecognized", t1), unknownFingerprint: "opaque-23" });
});

test("allowlist classifies observed labels and discards unknown text", () => {
  const cases = {
    "New Chat": "chat", "  NEW \t chats  ": "chat",
    "New Snap": "snap", "new snaps": "snap",
    "New Chats and Snaps": "chat_and_snap", "  NeW  cHaT \n and  sNaPs ": "chat_and_snap",
    "New chats and snap": "chat_and_snap", "New chat and snap": "chat_and_snap",
    Calling: "calling", "  CALLING ": "calling", "Calling...": "calling", "Calling…": "calling", "CALLING. ": "calling",
    "Missed call": "missed_call", "Missed call…": "missed_call", "MISSED   CALLS...": "missed_call", " Received. ": "viewed"
  };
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
  const changed = core.diffRows(same.state, [row(a, "chat", t2), row(b, "missed_call", t2)], t2, token);
  assert.equal(changed.events.length, 2);
  assert.deepEqual(changed.events.map((event) => event.event_type), ["chat", "missed_call"]);
  const records = core.appendUnique([], changed.events, a);
  assert.deepEqual(records.map((record) => record.is_target), [true, false]);
  assert.deepEqual(records.map(({ status_changed, datetime_changed }) => [status_changed, datetime_changed]), [[false, true], [true, true]]);
});

test("combined state is inferred from a single previous type, otherwise remains combined", () => {
  const combined = row(a, "chat_and_snap", t2);
  assert.deepEqual([core.eventForChange(row(a, "chat", t1), combined, t2, token).event_type, core.eventForChange(row(a, "chat", t1), combined, t2, token).confidence], ["snap", "inferred"]);
  assert.deepEqual([core.eventForChange(row(a, "snap", t1), combined, t2, token).event_type, core.eventForChange(row(a, "snap", t1), combined, t2, token).confidence], ["chat", "inferred"]);
  assert.deepEqual([core.eventForChange(row(a, "chat_and_snap", t1), combined, t2).event_type, core.eventForChange(row(a, "chat_and_snap", t1), combined, t2).confidence], ["chat_and_snap", "observed-label"]);
});

test("unknown status transition emits an event without label text or fingerprint", async () => {
  const unknown = await core.parseRow(fakeRow({ text: "private preview", datetime: t1 }), fingerprint);
  const result = core.diffRows(new Map([[a, row(a, "chat", t1)]]), [unknown], t2, token);
  assert.equal(result.events[0].event_type, "unrecognized");
  assert.equal(result.events[0].confidence, "unknown");
  assert.equal(result.events[0].status_changed, true);
  assert.equal(result.events[0].datetime_changed, false);
  assert.equal(JSON.stringify(result.events).includes("private preview"), false);
  assert.equal(JSON.stringify(result.events).includes("opaque"), false);
  assert.equal(core.validEvent(result.events[0]), true);
  const record = core.appendUnique([], result.events, a)[0];
  assert.equal(record.record_type, "event");
  assert.equal(record.status_changed, true);
  assert.equal(JSON.stringify(record).includes("private preview"), false);
});

test("different unknown labels are detected without retaining text in events", async () => {
  const first = await core.parseRow(fakeRow({ text: "unknown one" }), fingerprint);
  const second = await core.parseRow(fakeRow({ text: "another unknown label" }), fingerprint);
  const result = core.diffRows(new Map([[a, first]]), [second], t2, token);
  assert.equal(result.events.length, 1);
  assert.equal(result.events[0].event_type, "unrecognized");
  assert.equal(result.events[0].status_changed, true);
  assert.equal(result.events[0].datetime_changed, false);
  assert.equal(core.validEvent(result.events[0]), true);
  assert.equal(JSON.stringify(result.events).includes("unknown label"), false);
});

test("unchanged combined status and datetime cannot reveal another chat", () => {
  const baseline = core.diffRows(new Map(), [row(a, "chat_and_snap", t1)], t1);
  const unchanged = core.diffRows(baseline.state, [row(a, "chat_and_snap", t1)], t2);
  assert.deepEqual(unchanged.events, []);
});

test("repeated calls with unchanged row time have distinct transition keys", () => {
  let serial = 0;
  const nextToken = () => `00000000-0000-4000-8000-${String(++serial).padStart(12, "0")}`;
  let state = core.diffRows(new Map(), [row(a, "snap", t1)], t1, nextToken).state;
  const first = core.diffRows(state, [row(a, "calling", t1)], t2, nextToken);
  state = first.state;
  assert.equal(first.events[0].event_type, "calling");
  assert.equal(first.events[0].status_changed, true);
  assert.equal(first.events[0].datetime_changed, false);
  assert.equal(core.diffRows(state, [row(a, "calling", t1)], t2, nextToken).events.length, 0);
  const missed = core.diffRows(state, [row(a, "missed_call", t1)], t2, nextToken);
  assert.equal(missed.events[0].event_type, "missed_call");
  assert.equal(missed.events[0].datetime_changed, false);
  const second = core.diffRows(missed.state, [row(a, "calling", t1)], t3, nextToken);
  assert.notEqual(first.events[0].dedup_key, second.events[0].dedup_key);
  assert.equal(core.validEvent(first.events[0]), true);
  assert.equal(core.validEvent(second.events[0]), true);
  const saved = core.appendUnique([], [...first.events, ...missed.events, ...second.events, ...second.events], a);
  assert.equal(saved.filter((event) => event.event_type === "calling").length, 2);
  assert.equal(core.diffRows(new Map(), [row(a, "calling", t1)], t3, nextToken).events.length, 0);
});

test("calling punctuation changes are not separate transitions", async () => {
  const first = await core.parseRow(fakeRow({ text: "Calling..." }), fingerprint);
  const rerender = await core.parseRow(fakeRow({ text: " calling… " }), fingerprint);
  const baseline = core.diffRows(new Map(), [first], t1, token);
  assert.equal(core.diffRows(baseline.state, [rerender], t2, token).events.length, 0);
});

test("exact ringing markup is parsed without a time element", async () => {
  const markup = '<div class="ovUsZ"><span class="GQKvA" id="status-08a90cb8-21a9-5c6a-ac01-951f7277f002"><span class="lEeuK"><span class="nonIntl">Calling...</span></span></span></div>';
  const text = markup.match(/<span class="nonIntl">([^<]+)<\/span>/)[1];
  const fixture = fakeRow({ text });
  const query = fixture.querySelector;
  fixture.querySelector = (selector) => selector === "time[datetime]" ? null : query(selector);
  assert.deepEqual(await core.parseRow(fixture, fingerprint), row(a, "calling", null));
  assert.equal(core.classifyStatus("\u00a0Calling\u00a0…\u00a0"), "calling");
});

test("calling and unknown transient restoration is health only, new missed call remains an event", () => {
  let state = core.diffRows(new Map(), [row(a, "chat_and_snap", t1)], t1, token).state;
  const call = core.diffRows(state, [row(a, "calling", null)], t2, token);
  assert.equal(call.events[0].event_type, "calling");
  assert.equal(call.events[0].datetime_changed, false);
  const restored = core.diffRows(call.state, [row(a, "chat_and_snap", t1)], t2, token);
  assert.equal(restored.events.length, 0);
  assert.deepEqual(restored.restored, [a]);
  const unknown = core.diffRows(restored.state, [{ ...row(a, "unrecognized", null), unknownFingerprint: "x" }], t2, token);
  const restoredAgain = core.diffRows(unknown.state, [row(a, "chat_and_snap", t1)], t2, token);
  assert.equal(restoredAgain.events.length, 0);
  assert.deepEqual(restoredAgain.restored, [a]);
  const missed = core.diffRows(call.state, [row(a, "missed_call", t1)], t2, token);
  assert.equal(missed.events[0].event_type, "missed_call");
  const newer = core.diffRows(call.state, [row(a, "chat_and_snap", t2)], t2, token);
  assert.equal(newer.events[0].event_type, "chat_and_snap");
  assert.equal(newer.events[0].datetime_changed, true);
  state = core.diffRows(new Map(), [row(a, "calling", null)], t1, token).state;
  const noKnownTime = core.diffRows(state, [row(a, "missed_call", null)], t2, token);
  assert.equal(noKnownTime.events[0].datetime_changed, false);
  assert.equal(core.validEvent(noKnownTime.events[0]), true);
});

test("combined state after unread snap infers chat without timestamp change", () => {
  const event = core.eventForChange(row(a, "snap", t1), row(a, "chat_and_snap", t1), t2, token);
  assert.equal(event.event_type, "chat");
  assert.equal(event.confidence, "inferred");
  assert.equal(event.status_changed, true);
  assert.equal(event.datetime_changed, false);
  assert.equal(core.validEvent(event), true);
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
  const event = core.eventForChange(row(a, "chat", t1), row(a, "snap", t2), t2, token);
  assert.equal(core.validEvent(event), true);
  assert.equal(core.validEvent({ ...event, dedup_key: `${a}|private preview|${t2}` }), false);
  assert.equal(core.validEvent({ ...event, dedup_key: `${a}|snap|${t2}` }), false);
  assert.equal(core.validEvent({ ...event, observed_at: "invalid" }), false);
});
