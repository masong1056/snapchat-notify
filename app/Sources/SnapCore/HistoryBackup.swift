import Foundation
import CSQLite
import Darwin

public enum HistoryBackupError: LocalizedError {
    case sourceFile
    case createFile(Int32)
    case sqlite(String, Int32)
    case verification(String)
    public var errorDescription: String? {
        switch self {
        case .sourceFile: return "History backup failed at source-file (file unavailable or not regular)."
        case .createFile(let code): return "History backup failed at destination-create (POSIX code \(code))."
        case .sqlite(let step, let code): return "History backup failed at \(step) (SQLite code \(code))."
        case .verification(let step): return "History backup failed at \(step) (verification failed)."
        }
    }
}

public struct HistoryBackup {
    public init() {}
    public func copy(from source: URL, to destination: URL) throws {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: source.path),
              attrs[.type] as? FileAttributeType == .typeRegular else { throw HistoryBackupError.sourceFile }
        let fd = open(destination.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw HistoryBackupError.createFile(errno) }
        close(fd)
        var src: OpaquePointer?
        var dst: OpaquePointer?
        defer { if src != nil { sqlite3_close(src) }; if dst != nil { sqlite3_close(dst) } }
        let openSource = sqlite3_open_v2(source.path, &src, SQLITE_OPEN_READONLY, nil)
        guard openSource == SQLITE_OK else { throw HistoryBackupError.sqlite("source-open", openSource) }
        let openDestination = sqlite3_open_v2(destination.path, &dst, SQLITE_OPEN_READWRITE, nil)
        guard openDestination == SQLITE_OK else { throw HistoryBackupError.sqlite("destination-open", openDestination) }
        sqlite3_busy_timeout(src, 3000)
        sqlite3_busy_timeout(dst, 3000)
        sqlite3_extended_result_codes(src, 1)
        sqlite3_extended_result_codes(dst, 1)
        let begin = sqlite3_exec(src, "BEGIN", nil, nil, nil)
        guard begin == SQLITE_OK else { throw HistoryBackupError.sqlite("source-begin", begin) }
        defer { sqlite3_exec(src, "ROLLBACK", nil, nil, nil) }
        func scalar(_ db: OpaquePointer?, _ sql: String, _ step: String) throws -> String {
            var statement: OpaquePointer?
            let prepare = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
            guard prepare == SQLITE_OK else { throw HistoryBackupError.sqlite("\(step)-prepare", prepare) }
            defer { sqlite3_finalize(statement) }
            let result = sqlite3_step(statement)
            guard result == SQLITE_ROW else { throw HistoryBackupError.sqlite("\(step)-read", result) }
            guard let value = sqlite3_column_text(statement, 0) else { throw HistoryBackupError.verification(step) }
            return String(cString: value)
        }
        var counts: [String: String] = [:]
        for table in ["events", "health", "triggers"] {
            counts[table] = try scalar(src, "SELECT count(*) FROM \(table)", "source-count-\(table)")
        }
        guard let backup = sqlite3_backup_init(dst, "main", src, "main") else {
            throw HistoryBackupError.sqlite("backup-init", sqlite3_extended_errcode(dst))
        }
        let result = sqlite3_backup_step(backup, -1)
        let finish = sqlite3_backup_finish(backup)
        guard result == SQLITE_DONE else { throw HistoryBackupError.sqlite("backup-copy", result) }
        guard finish == SQLITE_OK else { throw HistoryBackupError.sqlite("backup-finish", finish) }
        guard try scalar(dst, "PRAGMA integrity_check", "integrity-check") == "ok" else {
            throw HistoryBackupError.verification("integrity-check")
        }
        for table in ["events", "health", "triggers"] {
            guard try scalar(dst, "SELECT count(*) FROM \(table)", "destination-count-\(table)") == counts[table] else {
                throw HistoryBackupError.verification("row-count-\(table)")
            }
        }
    }
}
