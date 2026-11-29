import XCTest
import CryptoKit
import CSQLite
@testable import SnapCore

private final class MigrationRunner: CommandRunning {
    let home: URL
    var loaded = Set(Agent.allCases.map(\.rawValue))
    var calls: [String] = []
    var failNext: String?
    init(home: URL) { self.home = home }
    func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) throws -> Int32 {
        let action = arguments[0]
        if action == "print" { return arguments[1].hasPrefix("gui/") ? 0 : 1 }
        calls.append(action + ":" + (arguments.last ?? ""))
        if failNext == action { failNext = nil; return 1 }
        if action == "bootout" { loaded.remove(String(arguments[1].split(separator: "/").last!)) }
        if action == "bootstrap" {
            let label = URL(fileURLWithPath: arguments[2]).deletingPathExtension().lastPathComponent
            loaded.insert(label)
        }
        return 0
    }
    func capture(_ executable: String, _ arguments: [String], timeout: TimeInterval) throws -> (Int32, String) {
        let label = String(arguments[1].split(separator: "/").last!)
        guard loaded.contains(label) else { return (1, "") }
        return (0, "path = \(home.appendingPathComponent("Library/LaunchAgents/\(label).plist").path)\n")
    }
}

final class MigrationTests: XCTestCase {
    private struct Fixture {
        let home: URL
        let source: URL
        let bundle: URL
        let runner: MigrationRunner
        let oldPlists: [Agent: Data]
    }
    private func fixture() throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("snap-migrate-\(UUID().uuidString)")
        let home = root.appendingPathComponent("home")
        let source = root.appendingPathComponent("checkout")
        let bundle = root.appendingPathComponent("bundle")
        let fm = FileManager.default
        for dir in [home.appendingPathComponent("Library/LaunchAgents"), home.appendingPathComponent("Library/Application Support"),
                    source.appendingPathComponent("helper/data"), bundle.appendingPathComponent("helper")] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        addTeardownBlock { try? fm.removeItem(at: root) }
        let config = Data(#"{"targetUuid":"11111111-1111-4111-8111-111111111111"}"#.utf8)
        try config.write(to: source.appendingPathComponent("helper/config.json"))
        try Data("event\n".utf8).write(to: source.appendingPathComponent("helper/data/events.jsonl"))
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(source.appendingPathComponent("helper/data/history.sqlite").path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, "CREATE TABLE events(x); CREATE TABLE health(x); CREATE TABLE triggers(x); INSERT INTO events VALUES(1); PRAGMA user_version=2;", nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
        var bundleFiles: [String: String] = [:]
        for name in ["node", "NODE-LICENSE", "node-version.json", "helper/cli.js", "helper/agent-runner.js"] {
            let data = Data(name.utf8)
            try data.write(to: bundle.appendingPathComponent(name))
            bundleFiles[name] = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
        try JSONSerialization.data(withJSONObject: ["version": 1, "nodeVersion": "v24", "bundle": String(repeating: "a", count: 64), "files": bundleFiles])
            .write(to: bundle.appendingPathComponent("manifest.json"))
        var entries: [[String: String]] = []
        var originals: [Agent: Data] = [:]
        for agent in Agent.allCases {
            let runner = source.appendingPathComponent("helper/agent-runner.js").path
            let log = source.appendingPathComponent("helper/data/agent-logs/\(agent == .chrome ? "chrome" : "watcher")").path
            let args = agent == .watcher
                ? ["/usr/bin/true", runner, log, "capture", "/usr/bin/true", source.appendingPathComponent("helper/cli.js").path, "watch", "--discovery"]
                : ["/usr/bin/true", runner, log, "quiet", "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
                   "--remote-debugging-address=127.0.0.1", "--remote-debugging-port=9222",
                   "--user-data-dir=\(home.appendingPathComponent("SnapChrome").path)", "https://www.snapchat.com/web"]
            let object: [String: Any] = ["Label": agent.rawValue, "ProgramArguments": args, "WorkingDirectory": source.path,
                                          "EnvironmentVariables": ["HOME": home.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"],
                                          "KeepAlive": true, "RunAtLoad": true, "ThrottleInterval": 30]
            let plist = try PropertyListSerialization.data(fromPropertyList: object, format: .xml, options: 0)
            let file = home.appendingPathComponent("Library/LaunchAgents/\(agent.rawValue).plist")
            try plist.write(to: file)
            originals[agent] = plist
            entries.append(["label": agent.rawValue, "file": file.path,
                            "hash": SHA256.hash(data: plist).map { String(format: "%02x", $0) }.joined()])
        }
        try JSONSerialization.data(withJSONObject: ["version": 1, "items": entries])
            .write(to: source.appendingPathComponent("helper/data/agents.json"))
        return Fixture(home: home, source: source, bundle: bundle, runner: MigrationRunner(home: home), oldPlists: originals)
    }
    private func service(_ fixture: Fixture, validate: @escaping (String, URL, URL) throws -> Void = { _,_,_ in },
                         healthy: @escaping (URL) throws -> Void = { _ in },
                         started: @escaping (URL, WatcherSnapshot, Date) throws -> Void = { _,_,_ in }) -> MigrationService {
        MigrationService(home: fixture.home, runner: fixture.runner, captureProcesses: { _,_ in [] },
                         verifyStopped: { _ in }, verifyStarted: started, validateConfig: validate, requireHealthy: healthy)
    }
    func testMigrationStopsBothBeforeStartingAndPreservesLegacy() throws {
        let f = try fixture()
        let service = service(f)
        try service.migrate(source: f.source, bundled: f.bundle)
        XCTAssertEqual(try service.journal()?.state, "complete")
        XCTAssertEqual(f.runner.calls.map { $0.components(separatedBy: ":")[0] }, ["bootout", "bootout", "bootstrap", "bootstrap"])
        XCTAssertEqual(try Data(contentsOf: f.source.appendingPathComponent("helper/data/events.jsonl")), Data("event\n".utf8))
        XCTAssertEqual(try Data(contentsOf: service.destination.appendingPathComponent("helper/data/events.jsonl")), Data("event\n".utf8))
        let client = LaunchctlClient(checkout: service.destination, home: f.home, runner: f.runner)
        XCTAssertTrue(try client.installed(.watcher))
        XCTAssertNoThrow(try client.verifyExecution())
        XCTAssertThrowsError(try service.migrate(source: f.source, bundled: f.bundle))
        try Data("tampered".utf8).write(to: service.destination.appendingPathComponent("runtime/helper/cli.js"))
        XCTAssertThrowsError(try client.verifyExecution())
        XCTAssertNoThrow(try AgentController(client: client, verifyWatcher: {}).stop())
    }
    func testMigrationBacksUpPrivateContactsWithoutChangingTheSource() throws {
        let f = try fixture()
        let original = f.source.appendingPathComponent("helper/data/contacts.sqlite")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(original.path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, """
            CREATE TABLE contacts(handle TEXT, candidate TEXT, nickname TEXT);
            CREATE TABLE observations(handle TEXT, name TEXT);
            CREATE TABLE event_labels(nonce TEXT, name TEXT);
            INSERT INTO contacts VALUES('private-handle','private-tag','Private name');
            INSERT INTO observations VALUES('private-handle','Private title');
            """, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
        let diagnostic = f.source.appendingPathComponent("helper/data/contacts-discovery-diagnostic.json")
        try Data(#"{"version":1,"started":1}"#.utf8).write(to: diagnostic)
        let before = try Data(contentsOf: original)
        let migration = service(f)
        try migration.migrate(source: f.source, bundled: f.bundle)
        XCTAssertEqual(try Data(contentsOf: original), before)
        let copy = migration.destination.appendingPathComponent("helper/data/contacts.sqlite")
        XCTAssertEqual(try Data(contentsOf: migration.destination.appendingPathComponent("helper/data/contacts-discovery-diagnostic.json")),
                       try Data(contentsOf: diagnostic))
        XCTAssertEqual(sqlite3_open_v2(copy.path, &db, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        var statement: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(db, "SELECT count(*) FROM observations", -1, &statement, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW)
        XCTAssertEqual(sqlite3_column_int(statement, 0), 1)
        sqlite3_finalize(statement)
        sqlite3_close(db)
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: copy.path)[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }
    func testFailedValidationRollsBackWithoutLosingOriginal() throws {
        let f = try fixture()
        let service = service(f, validate: { _, helper, _ in
            if helper.path.contains("/runtime/") { throw MigrationError.failed("simulated failure") }
        })
        XCTAssertThrowsError(try service.migrate(source: f.source, bundled: f.bundle))
        XCTAssertEqual(try service.journal()?.state, "rolled_back")
        for agent in Agent.allCases {
            XCTAssertEqual(try Data(contentsOf: f.home.appendingPathComponent("Library/LaunchAgents/\(agent.rawValue).plist")), f.oldPlists[agent])
        }
        XCTAssertEqual(f.runner.loaded.count, 2)
        XCTAssertNoThrow(try service.recover())
    }
    func testInterruptedRecoveryCanBeRetried() throws {
        let f = try fixture()
        var failRecovery = true
        let service = service(f, healthy: { url in
            if url.path != f.source.path { throw MigrationError.failed("simulated recovery failure") }
        }, started: { url, _, _ in
            if url.path == f.source.path && failRecovery { throw MigrationError.failed("simulated restart failure") }
        })
        XCTAssertThrowsError(try service.migrate(source: f.source, bundled: f.bundle))
        XCTAssertEqual(try service.journal()?.state, "pending")
        let snapshot = service.destination.appendingPathComponent("helper/data/.history-snapshot")
        try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: false)
        try Data("temporary".utf8).write(to: snapshot.appendingPathComponent("history.sqlite"))
        failRecovery = false
        XCTAssertNoThrow(try service.recover())
        XCTAssertEqual(try service.journal()?.state, "rolled_back")
        XCTAssertEqual(f.runner.loaded.count, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: snapshot.path))
    }
    func testPreflightFailureLeavesAgentsUntouched() throws {
        let f = try fixture()
        let service = service(f, validate: { _,_,_ in throw MigrationError.refused("invalid") })
        XCTAssertThrowsError(try service.migrate(source: f.source, bundled: f.bundle))
        XCTAssertTrue(f.runner.calls.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: service.destination.path))
    }
    func testStopAndBootstrapFailuresRestoreOldAgents() throws {
        for failedCommand in ["bootout", "bootstrap"] {
            let f = try fixture()
            f.runner.failNext = failedCommand
            let migration = service(f)
            XCTAssertThrowsError(try migration.migrate(source: f.source, bundled: f.bundle))
            XCTAssertEqual(try migration.journal()?.state, "rolled_back")
            XCTAssertEqual(f.runner.loaded.count, 2)
            for agent in Agent.allCases {
                XCTAssertEqual(try Data(contentsOf: f.home.appendingPathComponent("Library/LaunchAgents/\(agent.rawValue).plist")), f.oldPlists[agent])
            }
        }
    }
    func testUnsupportedDataAndWatcherTimeoutRollBack() throws {
        let f = try fixture()
        try Data("private".utf8).write(to: f.source.appendingPathComponent("helper/data/unsupported"))
        let migration = service(f)
        XCTAssertThrowsError(try migration.migrate(source: f.source, bundled: f.bundle))
        XCTAssertNil(try migration.journal())
        XCTAssertTrue(f.runner.calls.isEmpty)
        XCTAssertEqual(f.runner.loaded.count, 2)
        let other = try fixture()
        let timed = service(other, started: { url, _, _ in
            if url.path != other.source.path { throw MigrationError.failed("timeout") }
        })
        XCTAssertThrowsError(try timed.migrate(source: other.source, bundled: other.bundle))
        XCTAssertEqual(try timed.journal()?.state, "rolled_back")
        XCTAssertEqual(other.runner.loaded.count, 2)
    }
    func testRecoveryRefusesExternallyChangedAgent() throws {
        let f = try fixture()
        var failRecovery = true
        let service = service(f, healthy: { url in
            if url.path != f.source.path { throw MigrationError.failed("simulated failure") }
        }, started: { url, _, _ in
            if url.path == f.source.path && failRecovery { throw MigrationError.failed("simulated restart failure") }
        })
        XCTAssertThrowsError(try service.migrate(source: f.source, bundled: f.bundle))
        let agent = f.home.appendingPathComponent("Library/LaunchAgents/\(Agent.watcher.rawValue).plist")
        try Data("external".utf8).write(to: agent)
        let before = f.runner.calls.count
        failRecovery = false
        XCTAssertThrowsError(try service.recover())
        XCTAssertEqual(try Data(contentsOf: agent), Data("external".utf8))
        XCTAssertEqual(f.runner.calls.count, before)
    }
    func testRecoveryHandlesMixedOldAndNewAgentFiles() throws {
        let f = try fixture()
        var failRecovery = true
        let migration = service(f, healthy: { url in
            if url.path != f.source.path { throw MigrationError.failed("simulated failure") }
        }, started: { url, _, _ in
            if url.path == f.source.path && failRecovery { throw MigrationError.failed("simulated restart failure") }
        })
        XCTAssertThrowsError(try migration.migrate(source: f.source, bundled: f.bundle))
        let staged = migration.destination.appendingPathComponent("migration-backup/\(Agent.watcher.rawValue).new.plist")
        let current = f.home.appendingPathComponent("Library/LaunchAgents/\(Agent.watcher.rawValue).plist")
        try Data(contentsOf: staged).write(to: current)
        failRecovery = false
        XCTAssertNoThrow(try migration.recover())
        XCTAssertEqual(try migration.journal()?.state, "rolled_back")
        XCTAssertEqual(try Data(contentsOf: current), f.oldPlists[.watcher])
    }
    func testStopVerificationFailureRollsBack() throws {
        let f = try fixture()
        var checks = 0
        let migration = MigrationService(home: f.home, runner: f.runner, captureProcesses: { _,_ in [] },
            verifyStopped: { _ in checks += 1; if checks == 1 { throw MigrationError.failed("simulated stop timeout") } },
            verifyStarted: { _,_,_ in }, validateConfig: { _,_,_ in }, requireHealthy: { _ in })
        XCTAssertThrowsError(try migration.migrate(source: f.source, bundled: f.bundle))
        XCTAssertEqual(try migration.journal()?.state, "rolled_back")
        XCTAssertEqual(f.runner.loaded.count, 2)
    }
    func testRollbackRestoresAgentsBeforeRefusingUnknownSnapshotFile() throws {
        let f = try fixture()
        let migration = service(f, started: { root, _, _ in
            if root.path != f.source.path {
                let snapshot = root.appendingPathComponent("helper/data/.history-snapshot")
                try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: false)
                try Data("external".utf8).write(to: snapshot.appendingPathComponent("unexpected"))
                throw MigrationError.failed("simulated failure")
            }
        })
        XCTAssertThrowsError(try migration.migrate(source: f.source, bundled: f.bundle))
        XCTAssertEqual(try migration.journal()?.state, "pending")
        XCTAssertEqual(f.runner.loaded.count, 2)
        for agent in Agent.allCases {
            XCTAssertEqual(try Data(contentsOf: f.home.appendingPathComponent("Library/LaunchAgents/\(agent.rawValue).plist")),
                           f.oldPlists[agent])
        }
    }
    func testMissingManagedWatcherLockAndHeartbeatCannotCompleteMigration() throws {
        let f = try fixture()
        let migration = service(f, started: { root, previous, started in
            if root.path != f.source.path {
                try WatcherSnapshot.waitForRestart(checkout: root, previous: previous, started: started, timeout: 0,
                                                   pidCheck: { _ in .available })
            }
        })
        XCTAssertThrowsError(try migration.migrate(source: f.source, bundled: f.bundle))
        XCTAssertEqual(try migration.journal()?.state, "rolled_back")
        for agent in Agent.allCases {
            XCTAssertEqual(try Data(contentsOf: f.home.appendingPathComponent("Library/LaunchAgents/\(agent.rawValue).plist")),
                           f.oldPlists[agent])
        }
        XCTAssertEqual(f.runner.loaded.count, 2)
    }
    func testCopyFailureAfterStopRollsBack() throws {
        let f = try fixture()
        var firstStop = true
        let migration = MigrationService(home: f.home, runner: f.runner, captureProcesses: { _,_ in [] },
            verifyStopped: { _ in
                if firstStop {
                    firstStop = false
                    try Data("unexpected".utf8).write(to: f.source.appendingPathComponent("helper/data/new-file"))
                }
            },
            verifyStarted: { _,_,_ in }, validateConfig: { _,_,_ in }, requireHealthy: { _ in })
        XCTAssertThrowsError(try migration.migrate(source: f.source, bundled: f.bundle))
        XCTAssertEqual(try migration.journal()?.state, "rolled_back")
        XCTAssertEqual(f.runner.loaded.count, 2)
    }
    func testHistoryBackupFailureReportsStepAndRollsBack() throws {
        let f = try fixture()
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(f.source.appendingPathComponent("helper/data/history.sqlite").path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, "DROP TABLE triggers", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_close(db), SQLITE_OK)
        let migration = service(f)
        XCTAssertThrowsError(try migration.migrate(source: f.source, bundled: f.bundle)) { error in
            XCTAssertTrue(error.localizedDescription.contains("source-count-triggers-prepare (SQLite code 1)"))
            XCTAssertFalse(error.localizedDescription.contains(f.source.path))
        }
        XCTAssertEqual(try migration.journal()?.state, "rolled_back")
        XCTAssertEqual(f.runner.loaded.count, 2)
    }
    func testModifiedRuntimeManifestDoesNotAuthorizeChangedRuntime() throws {
        let f = try fixture()
        let migration = service(f)
        try migration.migrate(source: f.source, bundled: f.bundle)
        let runtime = migration.destination.appendingPathComponent("runtime")
        let file = runtime.appendingPathComponent("helper/cli.js")
        let changed = Data("modified".utf8)
        try changed.write(to: file)
        let manifestURL = runtime.appendingPathComponent("manifest.json")
        var manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any])
        var files = try XCTUnwrap(manifest["files"] as? [String: String])
        files["helper/cli.js"] = SHA256.hash(data: changed).map { String(format: "%02x", $0) }.joined()
        manifest["files"] = files
        try JSONSerialization.data(withJSONObject: manifest).write(to: manifestURL)
        XCTAssertNoThrow(try ManagedRuntime().verify(at: runtime))
        let client = LaunchctlClient(checkout: migration.destination, home: f.home, runner: f.runner)
        XCTAssertThrowsError(try client.verifyExecution())
        XCTAssertNoThrow(try AgentController(client: client, verifyWatcher: {}).stop())
    }
    func testConcurrentConfigEditIsPreservedAndPreventsRollbackRestart() throws {
        let f = try fixture()
        var firstStop = true
        let config = f.source.appendingPathComponent("helper/config.json")
        let edited = Data("externally edited".utf8)
        let migration = MigrationService(home: f.home, runner: f.runner, captureProcesses: { _,_ in [] },
            verifyStopped: { _ in
                if firstStop {
                    firstStop = false
                    try edited.write(to: config)
                }
            },
            verifyStarted: { _,_,_ in },
            validateConfig: { _,_, candidate in
                if try Data(contentsOf: candidate) == edited { throw MigrationError.refused("invalid edited config") }
            }, requireHealthy: { _ in })
        XCTAssertThrowsError(try migration.migrate(source: f.source, bundled: f.bundle))
        XCTAssertEqual(try Data(contentsOf: config), edited)
        XCTAssertEqual(try migration.journal()?.state, "pending")
        XCTAssertTrue(f.runner.loaded.isEmpty)
    }
    private func updatedBundle(_ f: Fixture) throws -> URL {
        let next = f.bundle.deletingLastPathComponent().appendingPathComponent("updated-bundle")
        try FileManager.default.copyItem(at: f.bundle, to: next)
        let cli = Data("updated backend".utf8)
        try cli.write(to: next.appendingPathComponent("helper/cli.js"))
        let url = next.appendingPathComponent("manifest.json")
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var files = try XCTUnwrap(object["files"] as? [String: String])
        files["helper/cli.js"] = SHA256.hash(data: cli).map { String(format: "%02x", $0) }.joined()
        object["files"] = files
        object["bundle"] = String(repeating: "b", count: 64)
        object["historySchema"] = 2
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        return next
    }
    private func updater(_ f: Fixture, started: @escaping (URL, WatcherSnapshot, Date) throws -> Void = { _,_,_ in },
                         healthy: @escaping (URL) throws -> Void = { _ in }) -> RuntimeUpdateService {
        RuntimeUpdateService(home: f.home, runner: f.runner, captureProcesses: { _,_ in [] }, verifyStopped: { _ in },
                             verifyStarted: started, validateConfig: { _,_,_ in }, requireHealthy: healthy)
    }
    func testRuntimeUpdatePreviewAndSuccessRebindsBothAgents() throws {
        let f = try fixture()
        let migration = service(f)
        try migration.migrate(source: f.source, bundled: f.bundle)
        let next = try updatedBundle(f)
        let update = updater(f)
        XCTAssertEqual(try update.preview(bundled: next).changedFiles, ["helper/cli.js"])
        f.runner.calls.removeAll()
        try update.update(bundled: next, approved: update.preview(bundled: next))
        XCTAssertEqual(try update.journal()?.state, "complete")
        XCTAssertEqual(f.runner.calls.map { $0.components(separatedBy: ":")[0] }, ["bootout", "bootout", "bootstrap", "bootstrap"])
        XCTAssertNoThrow(try LaunchctlClient(checkout: migration.destination, home: f.home, runner: f.runner).verifyExecution())
        XCTAssertThrowsError(try update.preview(bundled: next))
    }
    func testRuntimeUpdateRestoresRuntimeAndHistoryOnSchemaChange() throws {
        let f = try fixture()
        let migration = service(f)
        try migration.migrate(source: f.source, bundled: f.bundle)
        let next = try updatedBundle(f)
        let oldManifest = try Data(contentsOf: migration.destination.appendingPathComponent("runtime/manifest.json"))
        var firstStart = true
        let update = updater(f, started: { root, _, _ in
            if firstStart {
                firstStart = false
                var db: OpaquePointer?
                XCTAssertEqual(sqlite3_open(root.appendingPathComponent("helper/data/history.sqlite").path, &db), SQLITE_OK)
                XCTAssertEqual(sqlite3_exec(db, "PRAGMA user_version=3; DELETE FROM events;", nil, nil, nil), SQLITE_OK)
                sqlite3_close(db)
                throw MigrationError.failed("simulated failure")
            }
        })
        XCTAssertThrowsError(try update.update(bundled: next, approved: update.preview(bundled: next)))
        XCTAssertEqual(try update.journal()?.state, "rolled_back")
        XCTAssertEqual(try Data(contentsOf: migration.destination.appendingPathComponent("runtime/manifest.json")), oldManifest)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(migration.destination.appendingPathComponent("helper/data/history.sqlite").path, &db), SQLITE_OK)
        var statement: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(db, "SELECT (SELECT count(*) FROM events), (SELECT user_version FROM pragma_user_version)", -1, &statement, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW)
        XCTAssertEqual(sqlite3_column_int(statement, 0), 1)
        XCTAssertEqual(sqlite3_column_int(statement, 1), 2)
        sqlite3_finalize(statement)
        sqlite3_close(db)
        XCTAssertNoThrow(try LaunchctlClient(checkout: migration.destination, home: f.home, runner: f.runner).verifyExecution())
        XCTAssertEqual(f.runner.loaded.count, 2)
    }
    func testRuntimeUpdateRestoresContactsOnSchemaChange() throws {
        let f = try fixture()
        let migration = service(f)
        try migration.migrate(source: f.source, bundled: f.bundle)
        let file = migration.destination.appendingPathComponent("helper/data/contacts.sqlite")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(file.path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, """
            CREATE TABLE contacts(handle TEXT, candidate TEXT, nickname TEXT);
            CREATE TABLE observations(handle TEXT, name TEXT);
            CREATE TABLE event_labels(nonce TEXT, name TEXT);
            INSERT INTO contacts VALUES('private-handle','private-tag','Original name');
            PRAGMA user_version=1;
            """, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
        let next = try updatedBundle(f)
        let manifest = next.appendingPathComponent("manifest.json")
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String: Any])
        object["contactsSchema"] = 2
        try JSONSerialization.data(withJSONObject: object).write(to: manifest)
        var first = true
        let update = updater(f, started: { _,_,_ in
            if first {
                first = false
                XCTAssertEqual(sqlite3_open(file.path, &db), SQLITE_OK)
                XCTAssertEqual(sqlite3_exec(db, "UPDATE contacts SET nickname='Changed'; PRAGMA user_version=2;", nil, nil, nil), SQLITE_OK)
                sqlite3_close(db)
                throw MigrationError.failed("simulated failure")
            }
        })
        let preview = try update.preview(bundled: next)
        XCTAssertEqual(preview.originalContactsSchema, 1)
        XCTAssertThrowsError(try update.update(bundled: next, approved: preview))
        XCTAssertEqual(try update.journal()?.state, "rolled_back")
        XCTAssertEqual(sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        var statement: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(db, "SELECT nickname FROM contacts", -1, &statement, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW)
        XCTAssertEqual(String(cString: sqlite3_column_text(statement, 0)), "Original name")
        sqlite3_finalize(statement)
        sqlite3_close(db)
        XCTAssertEqual(f.runner.loaded.count, 2)
    }
    func testRuntimeUpdateRejectsUnmigratedContactsSchema() throws {
        let f = try fixture()
        let migration = service(f)
        try migration.migrate(source: f.source, bundled: f.bundle)
        let file = migration.destination.appendingPathComponent("helper/data/contacts.sqlite")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(file.path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, """
            CREATE TABLE contacts(handle TEXT);
            CREATE TABLE observations(handle TEXT);
            CREATE TABLE event_labels(handle TEXT);
            PRAGMA user_version=1;
            """, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
        let next = try updatedBundle(f)
        let manifest = next.appendingPathComponent("manifest.json")
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String: Any])
        object["contactsSchema"] = 2
        try JSONSerialization.data(withJSONObject: object).write(to: manifest)
        let update = updater(f)
        XCTAssertThrowsError(try update.update(bundled: next, approved: update.preview(bundled: next))) {
            XCTAssertTrue($0.localizedDescription.contains("contacts schema"))
        }
        XCTAssertEqual(try update.journal()?.state, "rolled_back")
        XCTAssertEqual(f.runner.loaded.count, 2)
    }
    func testRuntimeUpdateRecoveryRetriesAfterInterruptedRollback() throws {
        let f = try fixture()
        let migration = service(f)
        try migration.migrate(source: f.source, bundled: f.bundle)
        let next = try updatedBundle(f)
        var failRecovery = true
        var calls = 0
        let update = RuntimeUpdateService(home: f.home, runner: f.runner, captureProcesses: { _,_ in [] },
            verifyStopped: { _ in
                calls += 1
                if calls > 1 && failRecovery { throw MigrationError.failed("simulated interruption") }
            },
            verifyStarted: { _,_,_ in throw MigrationError.failed("simulated startup failure") },
            validateConfig: { _,_,_ in }, requireHealthy: { _ in })
        XCTAssertThrowsError(try update.update(bundled: next, approved: update.preview(bundled: next)))
        XCTAssertEqual(try update.journal()?.state, "pending")
        failRecovery = false
        let retry = updater(f)
        XCTAssertNoThrow(try retry.recover())
        XCTAssertEqual(try retry.journal()?.state, "rolled_back")
        XCTAssertNoThrow(try retry.recover())
        XCTAssertEqual(f.runner.loaded.count, 2)
        XCTAssertNoThrow(try LaunchctlClient(checkout: migration.destination, home: f.home, runner: f.runner).verifyExecution())
    }
    func testRuntimeUpdateRollsBackAtEachSwitchStage() throws {
        let stages = ["stopped", "history", "swapped", "plist-\(Agent.chrome.rawValue)",
                      "plist-\(Agent.watcher.rawValue)", "ownership", "started", "healthy"]
        for stage in stages {
            let f = try fixture()
            let migration = service(f)
            try migration.migrate(source: f.source, bundled: f.bundle)
            let old = try Data(contentsOf: migration.destination.appendingPathComponent("runtime/manifest.json"))
            let next = try updatedBundle(f)
            let update = RuntimeUpdateService(home: f.home, runner: f.runner, captureProcesses: { _,_ in [] },
                verifyStopped: { _ in }, verifyStarted: { _,_,_ in }, validateConfig: { _,_,_ in },
                requireHealthy: { _ in }, checkpoint: { point in
                    if point == stage { throw MigrationError.failed("simulated failure") }
                })
            XCTAssertThrowsError(try update.update(bundled: next, approved: update.preview(bundled: next)), stage)
            XCTAssertEqual(try update.journal()?.state, "rolled_back", stage)
            XCTAssertEqual(try Data(contentsOf: migration.destination.appendingPathComponent("runtime/manifest.json")), old, stage)
            XCTAssertEqual(f.runner.loaded.count, 2, stage)
            XCTAssertNoThrow(try LaunchctlClient(checkout: migration.destination, home: f.home, runner: f.runner).verifyExecution(), stage)
        }
    }
    func testRuntimeUpdateRefusesAChangedPreview() throws {
        let f = try fixture()
        try service(f).migrate(source: f.source, bundled: f.bundle)
        let next = try updatedBundle(f)
        let update = updater(f)
        let preview = try update.preview(bundled: next)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(update.root.appendingPathComponent("helper/data/history.sqlite").path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, "PRAGMA user_version=3", nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
        f.runner.calls.removeAll()
        XCTAssertThrowsError(try update.update(bundled: next, approved: preview))
        XCTAssertTrue(f.runner.calls.isEmpty)
    }
    func testRuntimeUpdateRecoversMixedPlistsAfterRecoveryInterruption() throws {
        let f = try fixture()
        let migration = service(f)
        try migration.migrate(source: f.source, bundled: f.bundle)
        let next = try updatedBundle(f)
        var stops = 0
        let update = RuntimeUpdateService(home: f.home, runner: f.runner, captureProcesses: { _,_ in [] },
            verifyStopped: { _ in
                stops += 1
                if stops == 2 { throw MigrationError.failed("simulated recovery interruption") }
            },
            verifyStarted: { _,_,_ in }, validateConfig: { _,_,_ in }, requireHealthy: { _ in },
            checkpoint: { point in
                if point == "plist-\(Agent.chrome.rawValue)" { throw MigrationError.failed("simulated switch interruption") }
            })
        XCTAssertThrowsError(try update.update(bundled: next, approved: update.preview(bundled: next)))
        XCTAssertEqual(try update.journal()?.state, "pending")
        try updater(f).recover()
        XCTAssertEqual(try update.journal()?.state, "rolled_back")
        XCTAssertEqual(f.runner.loaded.count, 2)
        XCTAssertNoThrow(try LaunchctlClient(checkout: migration.destination, home: f.home, runner: f.runner).verifyExecution())
    }
}
