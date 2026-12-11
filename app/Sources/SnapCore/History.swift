import Foundation
import CSQLite

public enum EventType: String, CaseIterable, Identifiable {
    case chat, snap, calling, missedCall = "missed_call", typing, unrecognized
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .chat: return "Chat"
        case .snap: return "Snap"
        case .calling: return "Calling"
        case .missedCall: return "Missed call"
        case .typing: return "Typing"
        case .unrecognized: return "Unrecognized"
        }
    }
}

public struct EventRow: Identifiable {
    public let id: Int64
    public let observedAt: Date
    public let type: EventType
    public let isTarget: Bool
    public let automation: [String]
    public let contactLabel: String?
}

public struct HealthRow: Identifiable {
    public let id: Int64
    public let observedAt: Date
    public let label: String
    public let gapDuration: TimeInterval?
}

public struct HistorySnapshot {
    public let events: [EventRow]
    public let health: [HealthRow]
    public let lastEvent: EventRow?
    public let lastShortcut: Date?
    public let lastShortcutResult: ShortcutResult?
    public let contactLabelsUnavailable: Bool
}

public struct ShortcutResult {
    public let observedAt: Date
    public let label: String
}

public enum HistoryError: LocalizedError {
    case unavailable, query, invalidRecord
    public var errorDescription: String? {
        switch self {
        case .unavailable: return "History database is unavailable or cannot be opened read-only."
        case .query: return "History database could not be read; it may be busy or have an unsupported schema."
        case .invalidRecord: return "History contains an invalid timestamp or record."
        }
    }
}

private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

private func string(_ statement: OpaquePointer?, _ index: Int32) -> String? {
    guard let value = sqlite3_column_text(statement, index) else { return nil }
    return String(cString: value)
}

private func healthLabel(_ value: String) -> String {
    let labels: [String: String] = [
        "cdp-connected": "Debug connection established", "disconnected": "Debug connection lost",
        "target-attached": "Browser target attached", "hook-installed": "Notification hook installed",
        "hook-unavailable": "Notification hook unavailable", "hook-install-failed": "Hook installation failed",
        "history-error": "History database unavailable", "watcher-started": "Watcher started",
        "watcher-restarted": "Watcher restarted", "watcher-stopped": "Watcher stopped",
        "gap-started": "Monitoring gap started", "gap-down": "Monitoring gap reached threshold",
        "gap-recovered": "Monitoring gap recovered", "gap-reason-changed": "Gap reason changed",
        "alert-started": "Gap alert started", "alert-dry-run": "Gap alert dry run",
        "alert-success": "Gap alert completed", "alert-failure": "Gap alert failed",
        "alert-timeout": "Gap alert timed out", "alert-queued": "Gap alert queued",
        "alert-superseded": "Queued gap alert superseded", "alert-skipped-cooldown": "Gap alert skipped",
        "page-crashed": "Snapchat tab crashed", "browser-cache-recovered": "Browser cache moved aside after crashes",
        "browser-recovery-failed": "Browser crash recovery did not complete"
    ]
    return labels[value] ?? "Other monitor health record"
}

private func automationLabels(_ value: String?) -> [String] {
    guard let value else { return [] }
    let states = ["success": "Succeeded", "failure": "Failed", "timeout": "Timed out", "started": "Started",
                  "dry_run": "Dry run", "skipped_cooldown": "Cooldown", "skipped_overlap": "Overlap",
                  "skipped_duplicate": "Duplicate", "state_error": "State error"]
    var labels: [String] = []
    for pair in value.split(separator: "|") {
        let parts = pair.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2, ["shortcut", "script"].contains(parts[0]), let status = states[parts[1]] else { continue }
        let label = "\(parts[0] == "shortcut" ? "Shortcut" : "Script"): \(status)"
        if !labels.contains(label) { labels.append(label) }
    }
    return labels.sorted()
}

public struct HistoryReader {
    public init() {}

    public func read(database: URL, contactsDatabase: URL? = nil, filter: EventType? = nil,
                     newestFirst: Bool = true, limit: Int = 500) throws -> HistorySnapshot {
        var db: OpaquePointer?
        guard sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            if db != nil { sqlite3_close(db) }
            throw HistoryError.unavailable
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 1000)
        var contacts: OpaquePointer?
        var lookup: OpaquePointer?
        var labelsUnavailable = false
        if let file = contactsDatabase, FileManager.default.fileExists(atPath: file.path) {
            if sqlite3_open_v2(file.path, &contacts, SQLITE_OPEN_READONLY, nil) == SQLITE_OK {
                sqlite3_busy_timeout(contacts, 1000)
                if sqlite3_prepare_v2(contacts, "SELECT name FROM event_labels WHERE nonce=?", -1, &lookup, nil) != SQLITE_OK {
                    labelsUnavailable = true
                }
            } else { labelsUnavailable = true }
        }
        defer { if lookup != nil { sqlite3_finalize(lookup) }; if contacts != nil { sqlite3_close(contacts) } }
        func label(_ nonce: String?) -> String? {
            guard let lookup, let nonce else { return nil }
            sqlite3_reset(lookup)
            sqlite3_clear_bindings(lookup)
            sqlite3_bind_text(lookup, 1, nonce, -1, transient)
            let result = sqlite3_step(lookup)
            if result == SQLITE_DONE { return nil }
            guard result == SQLITE_ROW, let value = string(lookup, 0), !value.isEmpty, value.utf16.count <= 128,
                  !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
                  value.range(of: #"(?i)[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"#, options: .regularExpression) == nil else {
                labelsUnavailable = true
                return nil
            }
            return value
        }
        let events = try readEvents(db, filter: filter, newestFirst: newestFirst, limit: max(1, min(limit, 500)), label: label)
        let last = filter == nil && newestFirst ? events.first : try readEvents(db, filter: nil, newestFirst: true, limit: 1, label: label).first
        return HistorySnapshot(events: events, health: try readHealth(db), lastEvent: last,
                               lastShortcut: try lastShortcut(db), lastShortcutResult: try latestShortcutResult(db),
                               contactLabelsUnavailable: labelsUnavailable)
    }

    private func prepare(_ db: OpaquePointer?, _ sql: String) throws -> OpaquePointer? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw HistoryError.query }
        return statement
    }

    private func readEvents(_ db: OpaquePointer?, filter: EventType?, newestFirst: Bool, limit: Int,
                            label: (String?) -> String?) throws -> [EventRow] {
        let order = newestFirst ? "DESC" : "ASC"
        let whereClause = filter == nil ? "" : "WHERE event_type = ?"
        let sql = """
        WITH selected AS (
          SELECT rowid AS id, nonce, observed_at, event_type, is_target FROM events \(whereClause)
          ORDER BY observed_at \(order), rowid \(order) LIMIT \(limit)
        )
        SELECT s.id, s.observed_at, s.event_type, s.is_target,
          group_concat(CASE WHEN t.trigger_kind IN ('shortcut','script') AND t.status IN
            ('success','failure','timeout','started','dry_run','skipped_cooldown','skipped_overlap','skipped_duplicate','state_error')
            THEN t.trigger_kind || ':' || t.status END, '|'), s.nonce
        FROM selected s LEFT JOIN triggers t ON t.nonce = s.nonce
        GROUP BY s.id ORDER BY s.observed_at \(order), s.id \(order)
        """
        let statement = try prepare(db, sql)
        defer { sqlite3_finalize(statement) }
        if let filter { sqlite3_bind_text(statement, 1, filter.rawValue, -1, transient) }
        var rows: [EventRow] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { break }
            guard result == SQLITE_ROW else { throw HistoryError.query }
            guard let timestamp = string(statement, 1), let date = parseDate(timestamp),
                  let rawType = string(statement, 2), sqlite3_column_type(statement, 3) == SQLITE_INTEGER,
                  [0, 1].contains(sqlite3_column_int(statement, 3)) else { throw HistoryError.invalidRecord }
            rows.append(EventRow(id: sqlite3_column_int64(statement, 0), observedAt: date,
                                 type: EventType(rawValue: rawType) ?? .unrecognized,
                                 isTarget: sqlite3_column_int(statement, 3) == 1,
                                 automation: automationLabels(string(statement, 4)),
                                 contactLabel: sqlite3_column_int(statement, 3) == 1 ? label(string(statement, 5)) : nil))
        }
        return rows
    }

    private func readHealth(_ db: OpaquePointer?) throws -> [HealthRow] {
        let statement = try prepare(db, "SELECT rowid, observed_at, health, gap_duration_ms FROM health ORDER BY observed_at DESC, rowid DESC LIMIT 100")
        defer { sqlite3_finalize(statement) }
        var rows: [HealthRow] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { break }
            guard result == SQLITE_ROW else { throw HistoryError.query }
            guard let timestamp = string(statement, 1), let date = parseDate(timestamp),
                  let name = string(statement, 2) else { throw HistoryError.invalidRecord }
            let gap = sqlite3_column_type(statement, 3) == SQLITE_NULL ? nil : Double(sqlite3_column_int64(statement, 3)) / 1000
            rows.append(HealthRow(id: sqlite3_column_int64(statement, 0), observedAt: date,
                                  label: healthLabel(name), gapDuration: gap))
        }
        return rows
    }

    private func lastShortcut(_ db: OpaquePointer?) throws -> Date? {
        let statement = try prepare(db, "SELECT observed_at FROM triggers WHERE trigger_kind = 'shortcut' AND status = 'success' ORDER BY observed_at DESC LIMIT 1")
        defer { sqlite3_finalize(statement) }
        let result = sqlite3_step(statement)
        if result == SQLITE_DONE { return nil }
        guard result == SQLITE_ROW else { throw HistoryError.query }
        guard let value = string(statement, 0), let date = parseDate(value) else { throw HistoryError.invalidRecord }
        return date
    }

    private func latestShortcutResult(_ db: OpaquePointer?) throws -> ShortcutResult? {
        let statement = try prepare(db, "SELECT observed_at, status FROM triggers WHERE trigger_kind = 'shortcut' ORDER BY observed_at DESC, rowid DESC LIMIT 1")
        defer { sqlite3_finalize(statement) }
        let result = sqlite3_step(statement)
        if result == SQLITE_DONE { return nil }
        guard result == SQLITE_ROW else { throw HistoryError.query }
        guard let value = string(statement, 0), let date = parseDate(value),
              let status = string(statement, 1) else { throw HistoryError.invalidRecord }
        let label = automationLabels("shortcut:\(status)").first ?? "Shortcut: Unknown"
        return ShortcutResult(observedAt: date, label: label)
    }
}
