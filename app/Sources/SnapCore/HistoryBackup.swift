import Foundation
import CSQLite
import Darwin
import CryptoKit

public enum HistoryBackupError: LocalizedError {
    case sourceFile
    case createFile(Int32)
    case sqlite(String, Int32)
    case verification(String)
    case snapshot(String)
    public var errorDescription: String? {
        switch self {
        case .sourceFile: return "History backup failed at source-file (file unavailable or not regular)."
        case .createFile(let code): return "History backup failed at destination-create (POSIX code \(code))."
        case .sqlite(let step, let code): return "History backup failed at \(step) (SQLite code \(code))."
        case .verification(let step): return "History backup failed at \(step) (verification failed)."
        case .snapshot(let step): return "History backup failed at snapshot-\(step)."
        }
    }
}

public struct HistoryBackup {
    public init() {}
    public func copy(from source: URL, to destination: URL, tables: [String] = ["events", "health", "triggers"]) throws {
        guard !tables.isEmpty, tables.allSatisfy({ ["events", "health", "triggers", "contacts", "observations", "event_labels"].contains($0) }) else {
            throw HistoryBackupError.verification("table-list")
        }
        let directory = destination.deletingLastPathComponent().appendingPathComponent(".history-snapshot")
        guard mkdir(directory.path, 0o700) == 0 else { throw HistoryBackupError.snapshot("create") }
        do {
            try copySnapshot(from: source, to: directory)
            try backup(from: directory.appendingPathComponent("history.sqlite"), to: destination, tables: tables)
        } catch {
            do { try cleanupSnapshot(in: destination.deletingLastPathComponent()) }
            catch { throw HistoryBackupError.snapshot("cleanup") }
            throw error
        }
        try cleanupSnapshot(in: destination.deletingLastPathComponent())
    }

    public func cleanupSnapshot(in directory: URL) throws {
        let snapshot = directory.appendingPathComponent(".history-snapshot")
        var metadata = stat()
        if lstat(snapshot.path, &metadata) != 0 {
            guard errno == ENOENT else { throw HistoryBackupError.snapshot("cleanup") }
            return
        }

        guard (metadata.st_mode & S_IFMT) == S_IFDIR else { throw HistoryBackupError.snapshot("cleanup") }
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: snapshot.path) else {
            throw HistoryBackupError.snapshot("cleanup")
        }
        guard Set(names).isSubset(of: ["history.sqlite", "history.sqlite-wal", "history.sqlite-shm", "history.sqlite-journal"]) else {
            throw HistoryBackupError.snapshot("cleanup")
        }
        for name in names {
            let file = snapshot.appendingPathComponent(name)
            var attrs = stat()
            guard lstat(file.path, &attrs) == 0, (attrs.st_mode & S_IFMT) == S_IFREG else {
                throw HistoryBackupError.snapshot("cleanup")
            }
            do { try fm.removeItem(at: file) }
            catch { throw HistoryBackupError.snapshot("cleanup") }
        }
        do { try fm.removeItem(at: snapshot) }
        catch { throw HistoryBackupError.snapshot("cleanup") }
    }

    public func restore(from backup: URL, to destination: URL, tables: [String] = ["events", "health", "triggers"]) throws {
        guard !tables.isEmpty, tables.allSatisfy({ ["events", "health", "triggers", "contacts", "observations", "event_labels"].contains($0) }) else {
            throw HistoryBackupError.verification("table-list")
        }
        var sourceInfo = stat()
        guard lstat(backup.path, &sourceInfo) == 0, (sourceInfo.st_mode & S_IFMT) == S_IFREG else {
            throw HistoryBackupError.sourceFile
        }
        try self.backup(from: backup, to: destination, replacing: true, tables: tables)
    }

    public func schemaVersion(ofPrivateCopy database: URL) throws -> Int32 {
        try schemaVersion(database, flags: SQLITE_OPEN_READWRITE)
    }

    public func schemaVersionOfLiveDatabase(_ database: URL) throws -> Int32 {
        try schemaVersion(database, flags: SQLITE_OPEN_READONLY)
    }

    private func schemaVersion(_ database: URL, flags: Int32) throws -> Int32 {
        var info = stat()
        guard lstat(database.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            throw HistoryBackupError.sourceFile
        }
        var db: OpaquePointer?
        defer { if db != nil { sqlite3_close(db) } }
        let result = sqlite3_open_v2(database.path, &db, flags, nil)
        guard result == SQLITE_OK else { throw HistoryBackupError.sqlite("schema-open", result) }
        var statement: OpaquePointer?
        let prepared = sqlite3_prepare_v2(db, "PRAGMA user_version", -1, &statement, nil)
        guard prepared == SQLITE_OK else { throw HistoryBackupError.sqlite("schema-prepare", prepared) }
        defer { sqlite3_finalize(statement) }
        let read = sqlite3_step(statement)
        guard read == SQLITE_ROW else { throw HistoryBackupError.sqlite("schema-read", read) }
        return sqlite3_column_int(statement, 0)
    }

    private func copySnapshot(from source: URL, to directory: URL) throws {
        let fm = FileManager.default
        let wal = URL(fileURLWithPath: source.path + "-wal")
        let journal = URL(fileURLWithPath: source.path + "-journal")
        func metadata(_ file: URL, required: Bool) throws -> stat? {
            var value = stat()
            if lstat(file.path, &value) != 0 {
                if !required && errno == ENOENT { return nil }
                throw HistoryBackupError.sourceFile
            }
            guard (value.st_mode & S_IFMT) == S_IFREG else { throw HistoryBackupError.sourceFile }
            return value
        }
        func digest(_ file: URL) throws -> Data {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            var hash = SHA256()
            while let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty { hash.update(data: chunk) }
            return Data(hash.finalize())
        }
        let original = try metadata(source, required: true)!
        let originalWAL = try metadata(wal, required: false)
        let originalJournal = try metadata(journal, required: false)
        var sources = [(source, "history.sqlite")]
        if originalWAL != nil { sources.append((wal, "history.sqlite-wal")) }
        if originalJournal != nil { sources.append((journal, "history.sqlite-journal")) }
        for (file, filename) in sources {
            let target = directory.appendingPathComponent(filename)
            do {
                try fm.copyItem(at: file, to: target)
                try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
                guard try digest(file) == digest(target) else { throw HistoryBackupError.snapshot("source-changed") }
            } catch let error as HistoryBackupError { throw error }
            catch { throw HistoryBackupError.snapshot("copy") }
        }
        func unchanged(_ before: stat, _ after: stat?) -> Bool {
            guard let after else { return false }
            return before.st_dev == after.st_dev && before.st_ino == after.st_ino &&
                before.st_size == after.st_size && before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec &&
                before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec
        }
        let finalWAL = try metadata(wal, required: false)
        let finalJournal = try metadata(journal, required: false)
        guard unchanged(original, try metadata(source, required: true)),
              (originalWAL == nil && finalWAL == nil) || (originalWAL.map { unchanged($0, finalWAL) } ?? false),
              (originalJournal == nil && finalJournal == nil) || (originalJournal.map { unchanged($0, finalJournal) } ?? false) else {
            throw HistoryBackupError.snapshot("source-changed")
        }
    }

    private func backup(from source: URL, to destination: URL, replacing: Bool = false,
                        tables: [String] = ["events", "health", "triggers"]) throws {
        let flags = replacing ? O_RDWR | O_NOFOLLOW : O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW
        let fd = open(destination.path, flags, 0o600)
        guard fd >= 0 else { throw HistoryBackupError.createFile(errno) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            close(fd)
            throw HistoryBackupError.createFile(EINVAL)
        }
        close(fd)
        var src: OpaquePointer?
        var dst: OpaquePointer?
        defer { if src != nil { sqlite3_close(src) }; if dst != nil { sqlite3_close(dst) } }
        let openSource = sqlite3_open_v2(source.path, &src, SQLITE_OPEN_READWRITE, nil)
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
        for table in tables {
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
        for table in tables {
            guard try scalar(dst, "SELECT count(*) FROM \(table)", "destination-count-\(table)") == counts[table] else {
                throw HistoryBackupError.verification("row-count-\(table)")
            }
        }
    }
}
