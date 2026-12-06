"use strict";

const crypto = require("node:crypto");
const { appendJsonl } = require("./lib");
const { historyAccepts } = require("./config");
const { History } = require("./history");
const { Triggers } = require("./triggers");

class Pipeline {
  constructor({ config, log, rawLog, database, stateFile, HistoryImpl = History, execute, labelEvent = () => {}, remotePublish = () => {} }) {
    this.config = config;
    this.log = log;
    this.rawLog = rawLog;
    this.database = database;
    this.HistoryImpl = HistoryImpl;
    this.labelEvent = labelEvent;
    this.remotePublish = remotePublish;
    this.history = null;
    this.nextRetry = 0;
    this.openHistory();
    this.triggers = new Triggers(config, stateFile, (record) => this.record(record), execute);
  }

  failHistory() {
    console.error("SQLite history unavailable; records remain in JSONL. Retry or import later.");
    appendJsonl(this.log, { record_type: "health", observed_at: new Date().toISOString(),
      health: "history-error", nonce: crypto.randomUUID() });
    this.nextRetry = Date.now() + 30000;
  }

  openHistory() {
    try {
      this.history = new this.HistoryImpl(this.database, this.config.history.retentionDays);
    } catch {
      this.failHistory();
    }
  }

  record(record, raw = false, sender, target) {
    if (raw) return appendJsonl(this.rawLog, record);
    const accepted = historyAccepts(record, this.config.history);
    if (record.record_type === "health" && !record.nonce) record = { ...record, nonce: crypto.randomUUID() };
    if (record.record_type !== "event" || accepted || this.config.history.jsonlAll) appendJsonl(this.log, record);
    if (!accepted) return;
    if (!this.history && Date.now() >= this.nextRetry) this.openHistory();
    let labelTarget = false;
    if (this.history) {
      try {
        const inserted = this.history.insert(record, target?.uuid ?? this.config.targetUuid);
        labelTarget = Boolean(inserted && record.record_type === "event" && record.is_target);
      } catch {
        try { this.history.close(); } catch { console.error("Could not close SQLite history."); }
        this.history = null;
        this.failHistory();
      }
    }
    if (record.record_type === "event") this.triggers.handle(record, sender, target);
    // Best effort and isolated: Remote can never change what is detected, stored or triggered.
    if (record.record_type === "event") { try { this.remotePublish(record, target); } catch { /* ignored */ } }
    if (labelTarget) {
      try { this.labelEvent(record, target); } catch { console.error("Could not save the local contact label."); }
    }
  }

  async close() {
    await this.triggers.drain();
    if (this.history) this.history.close();
  }
}

module.exports = { Pipeline };
