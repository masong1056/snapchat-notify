import XCTest
import CSQLite
@testable import SnapCore

final class HistoryTests: XCTestCase {
    func testReadOnlyHistoryJoinsFiltersSortsAndPreservesWAL() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("snap-db-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("history.sqlite")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(file.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let sql = """
        PRAGMA journal_mode=WAL;
        CREATE TABLE events (nonce TEXT PRIMARY KEY, observed_at TEXT, event_type TEXT, is_target INTEGER,
          identity_basis TEXT, confidence TEXT, hook TEXT, contact_uuid TEXT);
        CREATE TABLE triggers (attempt_id TEXT, status TEXT, observed_at TEXT, event_type TEXT, nonce TEXT,
          trigger_kind TEXT, exit_code INTEGER, duration_ms INTEGER);
        CREATE TABLE health (id TEXT PRIMARY KEY, observed_at TEXT, health TEXT, target_type TEXT,
          state TEXT, reason TEXT, transition TEXT, gap_duration_ms INTEGER, duration_ms INTEGER, exit_code INTEGER);
        INSERT INTO events VALUES ('n1','2026-11-29T07:59:00.000Z','chat',1,'uuid-candidate','hook-observed','page-show-notification','hidden');
        INSERT INTO events VALUES ('n2','2026-11-29T08:00:00.000Z','snap',0,'unconfirmed','hook-observed','page-show-notification',NULL);
        INSERT INTO triggers VALUES ('t1','started','2026-11-29T07:59:01.000Z','chat','n1','shortcut',NULL,NULL);
        INSERT INTO triggers VALUES ('t1','success','2026-11-29T07:59:02.000Z','chat','n1','shortcut',0,10);
        INSERT INTO triggers VALUES ('t2','dry_run','2026-11-29T08:00:01.000Z','snap','n2','script',NULL,NULL);
        INSERT INTO triggers VALUES ('t3','failure','2026-11-29T08:01:00.000Z','chat','n1','shortcut',1,20);
        INSERT INTO health VALUES ('h1','2026-11-29T08:00:02.000Z','gap-recovered',NULL,'healthy','none',NULL,2500,NULL,NULL);
        """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        let result = try HistoryReader().read(database: file)
        XCTAssertEqual(result.events.map(\.type), [.snap, .chat])
        XCTAssertEqual(result.events[0].automation, ["Script: Dry run"])
        XCTAssertTrue(result.events[1].automation.contains("Shortcut: Succeeded"))
        XCTAssertEqual(result.lastEvent?.type, .snap)
        XCTAssertEqual(result.lastShortcut, parseDate("2026-11-29T07:59:02.000Z"))
        XCTAssertEqual(result.lastShortcutResult?.label, "Shortcut: Failed")
        XCTAssertEqual(result.lastShortcutResult?.observedAt, parseDate("2026-11-29T08:01:00.000Z"))
        XCTAssertEqual(result.health.first?.gapDuration, 2.5)
        XCTAssertFalse(String(describing: result.events).contains("hidden"))
        let labels = root.appendingPathComponent("contacts.sqlite")
        var contacts: OpaquePointer?
        XCTAssertEqual(sqlite3_open(labels.path, &contacts), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(contacts, """
            CREATE TABLE event_labels(nonce TEXT, name TEXT);
            INSERT INTO event_labels VALUES('n1','Friend');
            INSERT INTO event_labels VALUES('n2','Ignored');
            """, nil, nil, nil), SQLITE_OK)
        sqlite3_close(contacts)
        let labeled = try HistoryReader().read(database: file, contactsDatabase: labels)
        XCTAssertNil(labeled.events[0].contactLabel)
        XCTAssertEqual(labeled.events[1].contactLabel, "Friend")
        XCTAssertFalse(labeled.contactLabelsUnavailable)
        let filtered = try HistoryReader().read(database: file, filter: .chat, newestFirst: false)
        XCTAssertEqual(filtered.events.map(\.type), [.chat])
        XCTAssertEqual(filtered.lastEvent?.type, .snap)
        let oldest = try HistoryReader().read(database: file, newestFirst: false)
        XCTAssertEqual(oldest.events.map(\.type), [.chat, .snap])
        let backup = root.appendingPathComponent("copy.sqlite")
        try HistoryBackup().copy(from: file, to: backup)
        let copied = try HistoryReader().read(database: backup)
        XCTAssertEqual(copied.events.map(\.type), [.snap, .chat])
        XCTAssertEqual(copied.health.count, 1)
        XCTAssertEqual(copied.lastShortcut, result.lastShortcut)
        XCTAssertThrowsError(try HistoryBackup().copy(from: file, to: backup))
    }

    func testMissingDatabaseIsNeverCreated() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("missing-\(UUID().uuidString).sqlite")
        XCTAssertThrowsError(try HistoryReader().read(database: file))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testHistoryBackupHandlesClosedWALAndNonDefaultPageSize() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("snap-closed-wal-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("history.sqlite")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(source.path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, """
            PRAGMA page_size=8192; PRAGMA journal_mode=WAL;
            CREATE TABLE events(x); CREATE TABLE health(x); CREATE TABLE triggers(x);
            INSERT INTO events VALUES(1);
            """, nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_close(db), SQLITE_OK)
        try HistoryBackup().copy(from: source, to: root.appendingPathComponent("backup.sqlite"))
    }

    func testHistoryBackupReportsSanitizedFailureStepAndCode() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("snap-backup-errors-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("private-name.sqlite")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(source.path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, "CREATE TABLE unrelated(secret TEXT);", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_close(db), SQLITE_OK)
        let destination = root.appendingPathComponent("copy.sqlite")
        XCTAssertThrowsError(try HistoryBackup().copy(from: source, to: destination)) { error in
            XCTAssertEqual(error.localizedDescription, "History backup failed at source-count-events-prepare (SQLite code 1).")
            XCTAssertFalse(error.localizedDescription.contains("private-name"))
            XCTAssertFalse(error.localizedDescription.contains("secret"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(".history-snapshot").path))
        XCTAssertThrowsError(try HistoryBackup().copy(from: source, to: destination)) { error in
            XCTAssertTrue(error.localizedDescription.contains("destination-create"))
            XCTAssertFalse(error.localizedDescription.contains("private-name"))
        }
    }

    func testBackupIncludesUncheckpointedWALWithoutTouchingOriginal() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("snap wal snapshot \(UUID().uuidString)")
        let sourceDir = root.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let live = root.appendingPathComponent("live.sqlite")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(live.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_exec(db, """
            PRAGMA journal_mode=WAL;
            CREATE TABLE events(x); CREATE TABLE health(x); CREATE TABLE triggers(x);
            PRAGMA wal_checkpoint(TRUNCATE);
            INSERT INTO events VALUES(1);
            """, nil, nil, nil), SQLITE_OK)
        let source = sourceDir.appendingPathComponent("history.sqlite")
        let wal = URL(fileURLWithPath: source.path + "-wal")
        try FileManager.default.copyItem(at: live, to: source)
        try FileManager.default.copyItem(atPath: live.path + "-wal", toPath: wal.path)
        let sourceBytes = try Data(contentsOf: source)
        let walBytes = try Data(contentsOf: wal)
        let sourceDate = try FileManager.default.attributesOfItem(atPath: source.path)[.modificationDate] as? Date
        let walDate = try FileManager.default.attributesOfItem(atPath: wal.path)[.modificationDate] as? Date
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path + "-shm"))
        var mainOnly: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2("file:\(source.path)?immutable=1", &mainOnly, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil), SQLITE_OK)
        var statement: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(mainOnly, "SELECT count(*) FROM events", -1, &statement, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW)
        XCTAssertEqual(sqlite3_column_int(statement, 0), 0)
        sqlite3_finalize(statement)
        sqlite3_close(mainOnly)
        let destination = root.appendingPathComponent("backup.sqlite")
        try HistoryBackup().copy(from: source, to: destination)
        var backup: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(destination.path, &backup, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_prepare_v2(backup, "SELECT count(*) FROM events", -1, &statement, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW)
        XCTAssertEqual(sqlite3_column_int(statement, 0), 1)
        sqlite3_finalize(statement)
        XCTAssertEqual(sqlite3_exec(backup, "PRAGMA journal_mode=WAL; INSERT INTO events VALUES(2);", nil, nil, nil), SQLITE_OK)
        sqlite3_close(backup)
        XCTAssertEqual(try Data(contentsOf: source), sourceBytes)
        XCTAssertEqual(try Data(contentsOf: wal), walBytes)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: source.path)[.modificationDate] as? Date, sourceDate)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: wal.path)[.modificationDate] as? Date, walDate)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path + "-shm"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(".history-snapshot").path))
    }

    func testSnapshotCleanupRefusesUnknownFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("snap-snapshot-cleanup-\(UUID().uuidString)")
        let snapshot = root.appendingPathComponent(".history-snapshot")
        try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let other = snapshot.appendingPathComponent("unexpected")
        try Data("external".utf8).write(to: other)
        XCTAssertThrowsError(try HistoryBackup().cleanupSnapshot(in: root))
        XCTAssertEqual(try Data(contentsOf: other), Data("external".utf8))
    }
}
