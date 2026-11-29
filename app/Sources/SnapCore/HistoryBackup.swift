import Foundation
import CSQLite
import Darwin

public enum HistoryBackupError: LocalizedError {
    case failed
    public var errorDescription: String? { "History could not be copied and verified safely." }
}

public struct HistoryBackup {
    public init() {}
    public func copy(from source: URL, to destination: URL) throws {
        let attrs = try FileManager.default.attributesOfItem(atPath: source.path)
        guard attrs[.type] as? FileAttributeType == .typeRegular else { throw HistoryBackupError.failed }
        let fd = open(destination.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw HistoryBackupError.failed }
        close(fd)
        var src: OpaquePointer?
        var dst: OpaquePointer?
        defer { if src != nil { sqlite3_close(src) }; if dst != nil { sqlite3_close(dst) } }
        guard sqlite3_open_v2(source.path, &src, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              sqlite3_open_v2(destination.path, &dst, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { throw HistoryBackupError.failed }
        sqlite3_busy_timeout(src, 3000)
        sqlite3_busy_timeout(dst, 3000)
        guard sqlite3_exec(src, "BEGIN", nil, nil, nil) == SQLITE_OK else { throw HistoryBackupError.failed }
        defer { sqlite3_exec(src, "ROLLBACK", nil, nil, nil) }
        func scalar(_ db: OpaquePointer?, _ sql: String) throws -> String {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw HistoryBackupError.failed }
            defer { sqlite3_finalize(statement) }
            guard sqlite3_step(statement) == SQLITE_ROW, let value = sqlite3_column_text(statement, 0) else {
                throw HistoryBackupError.failed
            }
            return String(cString: value)
        }
        var counts: [String: String] = [:]
        for table in ["events", "health", "triggers"] { counts[table] = try scalar(src, "SELECT count(*) FROM \(table)") }
        guard let backup = sqlite3_backup_init(dst, "main", src, "main") else { throw HistoryBackupError.failed }
        let result = sqlite3_backup_step(backup, -1)
        let finish = sqlite3_backup_finish(backup)
        guard result == SQLITE_DONE, finish == SQLITE_OK,
              try scalar(dst, "PRAGMA integrity_check") == "ok" else { throw HistoryBackupError.failed }
        for table in ["events", "health", "triggers"] {
            guard try scalar(dst, "SELECT count(*) FROM \(table)") == counts[table] else { throw HistoryBackupError.failed }
        }
    }
}
