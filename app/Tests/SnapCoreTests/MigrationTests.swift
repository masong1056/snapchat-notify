import XCTest
import CryptoKit
import CSQLite
import Darwin
@testable import SnapCore

private final class MigrationRunner: CommandRunning {
    let home: URL
    var loaded = Set(Agent.allCases.map(\.rawValue))
    var calls: [String] = []
    var failNext: String?
    /// Simulates a slow shutdown: `launchctl bootout` is killed by its timeout, but launchd still finishes the teardown.
    var timedOutBootouts = 0
    /// launchd answers the next N `launchctl bootout` calls with exit code 5 and does nothing (agent starting up).
    var refusedBootouts = 0
    var bootoutAttempts = 0
    /// For the next N `launchctl print` of an agent, it reports a state that is still changing; `flappingPids`
    /// makes the process id different on every answer. Otherwise it reports `state = running` and a fixed pid.
    var startingPolls = 0
    var flappingPids = false
    private var pidCounter = 100
    init(home: URL) { self.home = home }
    func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) throws -> Int32 {
        let action = arguments[0]
        if action == "print" { return arguments[1].hasPrefix("gui/") ? 0 : 1 }
        calls.append(action + ":" + (arguments.last ?? ""))
        if failNext == action { failNext = nil; return 1 }
        if action == "bootout" {
            bootoutAttempts += 1
            if refusedBootouts > 0 { refusedBootouts -= 1; return 5 }
            loaded.remove(String(arguments[1].split(separator: "/").last!))
            if timedOutBootouts > 0 { timedOutBootouts -= 1; throw ControlError.timedOut("A local command timed out.") }
        }
        if action == "bootstrap" {
            let label = URL(fileURLWithPath: arguments[2]).deletingPathExtension().lastPathComponent
            loaded.insert(label)
        }
        return 0
    }
    func capture(_ executable: String, _ arguments: [String], timeout: TimeInterval) throws -> (Int32, String) {
        let label = String(arguments[1].split(separator: "/").last!)
        guard loaded.contains(label) else { return (1, "") }
        var state = "running"
        if startingPolls > 0 { startingPolls -= 1; state = "spawn scheduled" }
        if flappingPids { pidCounter += 1 }
        return (0, "\tstate = \(state)\n\tpid = \(pidCounter)\n\tpath = \(home.appendingPathComponent("Library/LaunchAgents/\(label).plist").path)\n")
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
                         verifyStopped: { _ in }, verifyStarted: started, validateConfig: validate, requireHealthy: healthy,
                         pause: { _ in })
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
    func testManagedChromeProfileRequiresOwnedExactDefinition() throws {
        let f = try fixture()
        let migration = service(f)
        try migration.migrate(source: f.source, bundled: f.bundle)
        let client = LaunchctlClient(checkout: migration.destination, home: f.home, runner: f.runner)
        XCTAssertEqual(try client.chromeProfilePath(), f.home.appendingPathComponent("SnapChrome").path)

        let chrome = f.home.appendingPathComponent("Library/LaunchAgents/\(Agent.chrome.rawValue).plist")
        let manifest = migration.destination.appendingPathComponent("helper/data/agents.json")
        let originalPlist = try Data(contentsOf: chrome)
        let originalManifest = try Data(contentsOf: manifest)
        func replaceProfile(_ path: String, updateOwnership: Bool) throws {
            var object = try XCTUnwrap(PropertyListSerialization.propertyList(from: originalPlist, format: nil) as? [String: Any])
            var arguments = try XCTUnwrap(object["ProgramArguments"] as? [String])
            arguments[7] = "--user-data-dir=\(path)"
            object["ProgramArguments"] = arguments
            let data = try PropertyListSerialization.data(fromPropertyList: object, format: .xml, options: 0)
            try data.write(to: chrome)
            if updateOwnership {
                var ownership = try XCTUnwrap(JSONSerialization.jsonObject(with: originalManifest) as? [String: Any])
                var items = try XCTUnwrap(ownership["items"] as? [[String: String]])
                let index = try XCTUnwrap(items.firstIndex { $0["label"] == Agent.chrome.rawValue })
                items[index]["hash"] = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                ownership["items"] = items
                try JSONSerialization.data(withJSONObject: ownership).write(to: manifest)
            }
        }
        let managed = migration.destination.appendingPathComponent("chrome-profile").path
        try replaceProfile(managed, updateOwnership: false)
        XCTAssertThrowsError(try client.chromeProfilePath())
        try replaceProfile(managed, updateOwnership: true)
        XCTAssertEqual(try client.chromeProfilePath(), managed)
        try replaceProfile(f.home.appendingPathComponent("elsewhere").path, updateOwnership: true)
        XCTAssertThrowsError(try client.chromeProfilePath())
    }
    func testProfileSwitchWaitsForSignInAndRetainsLegacyProfile() throws {
        let f = try fixture()
        let migration = service(f)
        try service(f).migrate(source: f.source, bundled: f.bundle)
        let legacy = f.home.appendingPathComponent("SnapChrome")
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: false)
        let marker = legacy.appendingPathComponent("keep")
        try Data("keep".utf8).write(to: marker)
        var healthy = true
        let profiles = ProfileSwitchService(home: f.home, runner: f.runner, captureProcesses: { _,_ in [] },
            verifyStopped: { _ in }, verifyStarted: { _,_,_ in },
            requireHealthy: { _ in if !healthy { throw MigrationError.refused("Not signed in") } },
            verifyActiveChrome: { _ in })
        try profiles.switchProfile()
        XCTAssertEqual(try profiles.journal()?.state, "awaiting_sign_in")
        let chrome = try Data(contentsOf: f.home.appendingPathComponent("Library/LaunchAgents/\(Agent.chrome.rawValue).plist"))
        let definition = try XCTUnwrap(PropertyListSerialization.propertyList(from: chrome, format: nil) as? [String: Any])
        let arguments = try XCTUnwrap(definition["ProgramArguments"] as? [String])
        XCTAssertEqual(Array(arguments.suffix(3)), ["--no-first-run", "--no-default-browser-check", "https://www.snapchat.com/web"])
        XCTAssertEqual(try LaunchctlClient(checkout: migration.destination, home: f.home, runner: f.runner).chromeProfilePath(),
                       migration.destination.appendingPathComponent("chrome-profile").path)
        XCTAssertEqual(try Data(contentsOf: marker), Data("keep".utf8))
        healthy = false
        XCTAssertThrowsError(try profiles.completeAfterSignIn())
        XCTAssertEqual(try profiles.journal()?.state, "awaiting_sign_in")
        healthy = true
        try profiles.completeAfterSignIn()
        XCTAssertEqual(try profiles.journal()?.state, "complete")
    }

    func testProfileSwitchRestoresOwnedAgentsAfterInterruption() throws {
        for interruptedAt in ["stopped", "chrome", "ownership", "started"] {
            let f = try fixture()
            let migration = service(f)
            try migration.migrate(source: f.source, bundled: f.bundle)
            let oldChrome = try Data(contentsOf: f.home.appendingPathComponent("Library/LaunchAgents/\(Agent.chrome.rawValue).plist"))
            let oldOwnership = try Data(contentsOf: migration.destination.appendingPathComponent("helper/data/agents.json"))
            let profiles = ProfileSwitchService(home: f.home, runner: f.runner, captureProcesses: { _,_ in [] },
                verifyStopped: { _ in }, verifyStarted: { _,_,_ in }, requireHealthy: { _ in }, verifyActiveChrome: { _ in },
                checkpoint: { if $0 == interruptedAt { throw MigrationError.failed("fixture interruption") } })
            XCTAssertThrowsError(try profiles.switchProfile(), interruptedAt)
            XCTAssertEqual(try profiles.journal()?.state, "rolled_back", interruptedAt)
            XCTAssertEqual(try Data(contentsOf: f.home.appendingPathComponent("Library/LaunchAgents/\(Agent.chrome.rawValue).plist")), oldChrome)
            XCTAssertEqual(try Data(contentsOf: migration.destination.appendingPathComponent("helper/data/agents.json")), oldOwnership)
            XCTAssertNoThrow(try LaunchctlClient(checkout: migration.destination, home: f.home, runner: f.runner).verifyExecution())
        }
    }

    func testProfileSwitchRefusesExistingDestinationAndTamperedRecovery() throws {
        let f = try fixture()
        let migration = service(f)
        try migration.migrate(source: f.source, bundled: f.bundle)
        let profile = migration.destination.appendingPathComponent("chrome-profile")
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: false)
        let normal = ProfileSwitchService(home: f.home, runner: f.runner, captureProcesses: { _,_ in [] },
            verifyStopped: { _ in }, verifyStarted: { _,_,_ in }, requireHealthy: { _ in }, verifyActiveChrome: { _ in })
        XCTAssertThrowsError(try normal.switchProfile())
        XCTAssertNil(try normal.journal())
        try FileManager.default.removeItem(at: profile)
        try normal.switchProfile()
        let chrome = f.home.appendingPathComponent("Library/LaunchAgents/\(Agent.chrome.rawValue).plist")
        try Data("external change".utf8).write(to: chrome)
        XCTAssertThrowsError(try normal.recover())
        XCTAssertEqual(try Data(contentsOf: chrome), Data("external change".utf8))
    }

    func testProfileSwitchCanRestoreAfterSignInWithoutDeletingNewProfile() throws {
        let f = try fixture()
        let migration = service(f)
        try migration.migrate(source: f.source, bundled: f.bundle)
        let profiles = ProfileSwitchService(home: f.home, runner: f.runner, captureProcesses: { _,_ in [] },
            verifyStopped: { _ in }, verifyStarted: { _,_,_ in }, requireHealthy: { _ in }, verifyActiveChrome: { _ in })
        try profiles.switchProfile()
        let marker = migration.destination.appendingPathComponent("chrome-profile/keep")
        try Data("keep".utf8).write(to: marker)
        try profiles.recover()
        XCTAssertEqual(try profiles.journal()?.state, "rolled_back")
        XCTAssertEqual(try Data(contentsOf: marker), Data("keep".utf8))
        XCTAssertEqual(try LaunchctlClient(checkout: migration.destination, home: f.home, runner: f.runner).chromeProfilePath(),
                       f.home.appendingPathComponent("SnapChrome").path)
    }
    func testProfileSwitchRollsBackWhenNewChromeCannotBeVerified() throws {
        let f = try fixture()
        let migration = service(f)
        try migration.migrate(source: f.source, bundled: f.bundle)
        let profiles = ProfileSwitchService(home: f.home, runner: f.runner, captureProcesses: { _,_ in [] },
            verifyStopped: { _ in }, verifyStarted: { _,_,_ in }, requireHealthy: { _ in },
            verifyActiveChrome: { _ in throw ControlError.unavailable("fixture") })
        XCTAssertThrowsError(try profiles.switchProfile())
        XCTAssertEqual(try profiles.journal()?.state, "rolled_back")
        XCTAssertEqual(try LaunchctlClient(checkout: migration.destination, home: f.home, runner: f.runner).chromeProfilePath(),
                       f.home.appendingPathComponent("SnapChrome").path)
    }

    func testFreshSetupCreatesPrivateOwnedAgentsAndWaitsForSignIn() throws {
        let f = try fixture()
        for agent in Agent.allCases {
            try FileManager.default.removeItem(at: f.home.appendingPathComponent("Library/LaunchAgents/\(agent.rawValue).plist"))
        }
        f.runner.loaded.removeAll()
        var healthy = false
        let setup = FreshSetupService(home: f.home, runner: f.runner, captureProcesses: { _,_ in [] },
            verifyStopped: { _ in }, verifyStarted: { _,_,_ in }, validateConfig: { _,_,_ in },
            requireHealthy: { _ in if !healthy { throw MigrationError.refused("Not signed in") } },
            chromeAvailable: { true }, verifyActiveChrome: { _ in })
        XCTAssertEqual(InstallationInspector(home: f.home, savedPath: nil, managedAdoptionApplied: false).inspect(), .fresh)
        try setup.provision(bundled: f.bundle, savedPath: nil, managedAdoptionApplied: false)
        XCTAssertEqual(try setup.journal()?.state, "awaiting_sign_in")
        let fresh = try ConfigDocument(data: Data(contentsOf: setup.root.appendingPathComponent("helper/config.json")))
        XCTAssertFalse(fresh.initial.triggerEnabled)
        XCTAssertFalse(fresh.initial.triggerDryRun)
        XCTAssertTrue(fresh.initial.actions.isEmpty)
        let client = LaunchctlClient(checkout: setup.root, home: f.home, runner: f.runner)
        XCTAssertEqual(try client.chromeProfilePath(), setup.root.appendingPathComponent("chrome-profile").path)
        let chrome = try Data(contentsOf: f.home.appendingPathComponent("Library/LaunchAgents/\(Agent.chrome.rawValue).plist"))
        let definition = try XCTUnwrap(PropertyListSerialization.propertyList(from: chrome, format: nil) as? [String: Any])
        let arguments = try XCTUnwrap(definition["ProgramArguments"] as? [String])
        XCTAssertEqual(Array(arguments.suffix(3)), ["--no-first-run", "--no-default-browser-check", "https://www.snapchat.com/web"])
        for file in [setup.root.appendingPathComponent("helper/config.json"), setup.root.appendingPathComponent("helper/data/agents.json")] {
            XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        }
        XCTAssertThrowsError(try setup.completeAfterSignIn())
        healthy = true
        try setup.completeAfterSignIn()
        XCTAssertEqual(try setup.journal()?.state, "complete")
        var changed = definition
        var changedArguments = arguments
        changedArguments[8] = "--enable-crash-reporter"
        changed["ProgramArguments"] = changedArguments
        let changedData = try PropertyListSerialization.data(fromPropertyList: changed, format: .xml, options: 0)
        try changedData.write(to: f.home.appendingPathComponent("Library/LaunchAgents/\(Agent.chrome.rawValue).plist"))
        let manifest = setup.root.appendingPathComponent("helper/data/agents.json")
        var ownership = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String: Any])
        var items = try XCTUnwrap(ownership["items"] as? [[String: String]])
        let index = try XCTUnwrap(items.firstIndex { $0["label"] == Agent.chrome.rawValue })
        items[index]["hash"] = SHA256.hash(data: changedData).map { String(format: "%02x", $0) }.joined()
        ownership["items"] = items
        try JSONSerialization.data(withJSONObject: ownership).write(to: manifest)
        XCTAssertThrowsError(try client.chromeProfilePath())
        XCTAssertThrowsError(try setup.provision(bundled: f.bundle, savedPath: nil, managedAdoptionApplied: false))
    }

        func testManagedUninstallResumesAndLeavesExternalFilesUntouched() throws {
            let f = try fixture()
            for agent in Agent.allCases {
                try FileManager.default.removeItem(at: f.home.appendingPathComponent("Library/LaunchAgents/\(agent.rawValue).plist"))
            }
            f.runner.loaded.removeAll()
            let setup = FreshSetupService(home: f.home, runner: f.runner, captureProcesses: { _,_ in [] },
                verifyStopped: { _ in }, verifyStarted: { _,_,_ in }, validateConfig: { _,_,_ in },
                requireHealthy: { _ in }, chromeAvailable: { true }, verifyActiveChrome: { _ in })
            try setup.provision(bundled: f.bundle, savedPath: nil, managedAdoptionApplied: false)
            try setup.completeAfterSignIn()
            let outside = f.home.appendingPathComponent("keep")
            try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false)
            try Data("keep".utf8).write(to: outside.appendingPathComponent("file"))
            try FileManager.default.createSymbolicLink(at: setup.root.appendingPathComponent("chrome-profile/link"),
                                                       withDestinationURL: outside)
            var fail = true
            let interrupted = ManagedUninstall(home: f.home, runner: f.runner, captureProcesses: { _,_ in [] },
                verifyStopped: { _ in }, checkpoint: { step in
                    if step == "removed-data" && fail { fail = false; throw ControlError.failed("fixture interruption") }
                })
            XCTAssertThrowsError(try interrupted.remove())
            XCTAssertEqual(InstallationInspector(home: f.home, savedPath: nil, managedAdoptionApplied: false).inspect(), .recovery(.uninstall))
            let resumed = ManagedUninstall(home: f.home, runner: f.runner, captureProcesses: { _,_ in [] }, verifyStopped: { _ in })
            let preserved = f.home.appendingPathComponent("preserved-root")
            try FileManager.default.moveItem(at: setup.root, to: preserved)
            try FileManager.default.createDirectory(at: setup.root, withIntermediateDirectories: false)
            try Data("replacement".utf8).write(to: setup.root.appendingPathComponent("keep"))
            XCTAssertThrowsError(try resumed.remove())
            XCTAssertEqual(try Data(contentsOf: setup.root.appendingPathComponent("keep")), Data("replacement".utf8))
            try FileManager.default.removeItem(at: setup.root)
            try FileManager.default.moveItem(at: preserved, to: setup.root)
            try resumed.remove()
            try resumed.finish()
            XCTAssertEqual(try Data(contentsOf: outside.appendingPathComponent("file")), Data("keep".utf8))
            XCTAssertTrue(FileManager.default.fileExists(atPath: f.source.appendingPathComponent("helper/config.json").path))
            XCTAssertEqual(InstallationInspector(home: f.home, savedPath: nil, managedAdoptionApplied: false).inspect(), .fresh)
            for agent in Agent.allCases {
                XCTAssertFalse(FileManager.default.fileExists(atPath: f.home.appendingPathComponent("Library/LaunchAgents/\(agent.rawValue).plist").path))
            }
        }

        func testManagedUninstallRefusesChangedAgentsAndResumesAfterFirstRemoval() throws {
            let f = try fixture()
            for agent in Agent.allCases {
                try FileManager.default.removeItem(at: f.home.appendingPathComponent("Library/LaunchAgents/\(agent.rawValue).plist"))
            }
            f.runner.loaded.removeAll()
            let setup = FreshSetupService(home: f.home, runner: f.runner, captureProcesses: { _,_ in [] },
                verifyStopped: { _ in }, verifyStarted: { _,_,_ in }, validateConfig: { _,_,_ in },
                requireHealthy: { _ in }, chromeAvailable: { true }, verifyActiveChrome: { _ in })
            try setup.provision(bundled: f.bundle, savedPath: nil, managedAdoptionApplied: false)
            try setup.completeAfterSignIn()
            let plist = f.home.appendingPathComponent("Library/LaunchAgents/\(Agent.chrome.rawValue).plist")
            let original = try Data(contentsOf: plist)
            try Data("changed".utf8).write(to: plist)
            let service = ManagedUninstall(home: f.home, runner: f.runner, captureProcesses: { _,_ in [] }, verifyStopped: { _ in })
            XCTAssertThrowsError(try service.remove())
            XCTAssertTrue(f.runner.loaded.contains(Agent.chrome.rawValue))
            XCTAssertFalse(try service.hasPendingRemoval())
            try original.write(to: plist)
            var fail = true
            let interrupted = ManagedUninstall(home: f.home, runner: f.runner, captureProcesses: { _,_ in [] },
                verifyStopped: { _ in }, checkpoint: { step in
                    if step == "removed-\(Agent.watcher.rawValue)" && fail {
                        fail = false
                        throw ControlError.failed("fixture interruption")
                    }
                })
            XCTAssertThrowsError(try interrupted.remove())
            XCTAssertTrue(try service.hasPendingRemoval())
            XCTAssertThrowsError(try LaunchctlClient(checkout: setup.root, home: f.home, runner: f.runner).verifyExecution()) {
                XCTAssertTrue($0.localizedDescription.contains("removal is in progress"))
            }
            let legacy = f.home.appendingPathComponent("SnapChrome")
            try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: false)
            try Data("legacy".utf8).write(to: legacy.appendingPathComponent("keep"))
            try service.remove()
            try service.finish()
            XCTAssertEqual(try Data(contentsOf: legacy.appendingPathComponent("keep")), Data("legacy".utf8))
            XCTAssertEqual(InstallationInspector(home: f.home, savedPath: nil, managedAdoptionApplied: false).inspect(), .uncertain)
        }

    func testManagedUninstallRefusesSymlinkedRootAndAgent() throws {
        let f = try fixture()
        for agent in Agent.allCases {
            try FileManager.default.removeItem(at: f.home.appendingPathComponent("Library/LaunchAgents/\(agent.rawValue).plist"))
        }

        f.runner.loaded.removeAll()
        let setup = FreshSetupService(home: f.home, runner: f.runner, captureProcesses: { _,_ in [] },
            verifyStopped: { _ in }, verifyStarted: { _,_,_ in }, validateConfig: { _,_,_ in },
            requireHealthy: { _ in }, chromeAvailable: { true }, verifyActiveChrome: { _ in })
        try setup.provision(bundled: f.bundle, savedPath: nil, managedAdoptionApplied: false)
        try setup.completeAfterSignIn()
        let moved = f.home.appendingPathComponent("preserved")
        try FileManager.default.moveItem(at: setup.root, to: moved)
        try FileManager.default.createSymbolicLink(at: setup.root, withDestinationURL: moved)
        let uninstall = ManagedUninstall(home: f.home, runner: f.runner, captureProcesses: { _,_ in [] }, verifyStopped: { _ in })
        XCTAssertThrowsError(try uninstall.remove())
        XCTAssertTrue(FileManager.default.fileExists(atPath: moved.appendingPathComponent("helper/config.json").path))
        XCTAssertEqual(f.runner.loaded, Set(Agent.allCases.map(\.rawValue)))
        try FileManager.default.removeItem(at: setup.root)
        try FileManager.default.moveItem(at: moved, to: setup.root)
        let agent = f.home.appendingPathComponent("Library/LaunchAgents/\(Agent.chrome.rawValue).plist")
        let original = try Data(contentsOf: agent)
        let external = f.home.appendingPathComponent("external.plist")
        try original.write(to: external)
        try FileManager.default.removeItem(at: agent)
        try FileManager.default.createSymbolicLink(at: agent, withDestinationURL: external)
        XCTAssertThrowsError(try uninstall.remove())
        XCTAssertEqual(try Data(contentsOf: external), original)
        XCTAssertTrue(FileManager.default.fileExists(atPath: setup.root.appendingPathComponent("helper/config.json").path))
        XCTAssertEqual(f.runner.loaded, Set(Agent.allCases.map(\.rawValue)))
    }

    func testManagedUninstallRefusesPendingSetupAndConcurrentUpdate() throws {
        let f = try fixture()
        for agent in Agent.allCases {
            try FileManager.default.removeItem(at: f.home.appendingPathComponent("Library/LaunchAgents/\(agent.rawValue).plist"))
        }
        f.runner.loaded.removeAll()
        let setup = FreshSetupService(home: f.home, runner: f.runner, captureProcesses: { _,_ in [] },
            verifyStopped: { _ in }, verifyStarted: { _,_,_ in }, validateConfig: { _,_,_ in },
            requireHealthy: { _ in }, chromeAvailable: { true }, verifyActiveChrome: { _ in })
        try setup.provision(bundled: f.bundle, savedPath: nil, managedAdoptionApplied: false)
        let uninstall = ManagedUninstall(home: f.home, runner: f.runner, captureProcesses: { _,_ in [] }, verifyStopped: { _ in })
        XCTAssertThrowsError(try uninstall.remove())
        XCTAssertFalse(try uninstall.hasPendingRemoval())
        try setup.completeAfterSignIn()
        let fd = open(setup.root.appendingPathComponent(".runtime-update.lock").path, O_RDWR | O_NOFOLLOW)
        XCTAssertGreaterThanOrEqual(fd, 0)
        XCTAssertEqual(flock(fd, LOCK_EX | LOCK_NB), 0)
        XCTAssertThrowsError(try uninstall.remove())
        XCTAssertFalse(try uninstall.hasPendingRemoval())
        close(fd)
        XCTAssertTrue(FileManager.default.fileExists(atPath: setup.root.appendingPathComponent("helper/config.json").path))
    }

    func testFreshSetupRealReadinessRetriesAndUnblocksRuntimePreview() throws {
        let f = try fixture()
        for agent in Agent.allCases {
            try FileManager.default.removeItem(at: f.home.appendingPathComponent("Library/LaunchAgents/\(agent.rawValue).plist"))
        }
        f.runner.loaded.removeAll()
        let next = try updatedBundle(f)
        let now = parseDate("2026-11-29T08:00:00.000Z")!
        var clock = now
        var listenerVerified = false
        let checks = LiveMigrationChecks(home: f.home, runner: f.runner)
        let setup = FreshSetupService(home: f.home, runner: f.runner, captureProcesses: { _,_ in [] },
            verifyStopped: { _ in }, verifyStarted: { _,_,_ in }, validateConfig: { _,_,_ in },
            requireHealthy: { root in
                let client = LaunchctlClient(checkout: root, home: f.home, runner: f.runner)
                try LiveMigrationChecks.waitForSetupReadiness(read: {
                    StateReader().read(checkout: root,
                        agents: AgentStates(chrome: try client.loaded(.chrome) ? .available : .unavailable,
                                            watcher: try client.loaded(.watcher) ? .available : .unavailable),
                        endpoint: .available, now: now, pidCheck: { _ in .available })
                }, verify: {
                    guard try client.installed(.chrome), try client.loaded(.chrome),
                          try client.chromeProfilePath() == root.appendingPathComponent("chrome-profile").path,
                          listenerVerified else { throw ControlError.unavailable("Fixture listener ownership failure.") }
                }, timeout: 2, now: { clock }, sleep: { clock = clock.addingTimeInterval($0) })
            }, chromeAvailable: { true }, verifyActiveChrome: { _ in })
        try setup.provision(bundled: f.bundle, savedPath: nil, managedAdoptionApplied: false)
        let data = setup.root.appendingPathComponent("helper/data")
        try FileManager.default.copyItem(at: f.source.appendingPathComponent("helper/data/history.sqlite"),
                                         to: data.appendingPathComponent("history.sqlite"))
        try Data(#"{"pid":1234}"#.utf8).write(to: data.appendingPathComponent("watch.lock"))
        func writeMonitor(ready: Bool) throws {
            let state: [String: Any] = [
                "version": 1, "state": ready ? "healthy" : "degraded",
                "reason": ready ? "none" : "page-unattached",
                "updated_at": "2026-11-29T08:00:00.000Z", "last_healthy_at": NSNull(),
                "gap_started_at": ready ? NSNull() : "2026-11-29T07:59:59.000Z" as Any,
                "last_gap_duration_ms": NSNull(), "down_reported": false,
                "last_alert": ["down": 0, "recovered": 0]
            ]
            try JSONSerialization.data(withJSONObject: state).write(to: data.appendingPathComponent("monitor-state.json"))
        }
        let update = checks.runtimeUpdateService()
        XCTAssertThrowsError(try update.preview(bundled: next)) {
            XCTAssertTrue($0.localizedDescription.contains("Finish the first setup"))
        }
        try writeMonitor(ready: false)
        XCTAssertThrowsError(try setup.completeAfterSignIn()) {
            XCTAssertTrue($0.localizedDescription.contains("did not become ready"))
        }
        XCTAssertEqual(try setup.journal()?.state, "awaiting_sign_in")
        try writeMonitor(ready: true)
        clock = now
        XCTAssertThrowsError(try setup.completeAfterSignIn()) {
            XCTAssertTrue($0.localizedDescription.contains("Fixture listener ownership failure"))
        }
        XCTAssertEqual(try setup.journal()?.state, "awaiting_sign_in")
        listenerVerified = true
        try setup.completeAfterSignIn()
        XCTAssertEqual(try setup.journal()?.state, "complete")
        let status = StateReader().read(checkout: setup.root,
            agents: AgentStates(chrome: .available, watcher: .available), endpoint: .available,
            now: now, pidCheck: { _ in .available })
        XCTAssertEqual(status.overall.level, .degraded)
        XCTAssertTrue(status.setupReady)
        XCTAssertEqual(try update.preview(bundled: next).changedFiles, ["helper/cli.js"])
    }

    func testProfileSwitchUsesRealReadinessWithNoTargets() throws {
        let f = try fixture()
        let migration = service(f)
        try migration.migrate(source: f.source, bundled: f.bundle)
        let next = try updatedBundle(f)
        let root = migration.destination
        try Data(#"{"targets":[]}"#.utf8).write(to: root.appendingPathComponent("helper/config.json"))
        let now = parseDate("2026-11-29T08:00:00.000Z")!
        let profiles = ProfileSwitchService(home: f.home, runner: f.runner, captureProcesses: { _,_ in [] },
            verifyStopped: { _ in }, verifyStarted: { _,_,_ in }, requireHealthy: { _ in }, requireSetupReady: { root in
                let client = LaunchctlClient(checkout: root, home: f.home, runner: f.runner)
                try LiveMigrationChecks.waitForSetupReadiness(read: {
                    StateReader().read(checkout: root,
                        agents: AgentStates(chrome: try client.loaded(.chrome) ? .available : .unavailable,
                                            watcher: try client.loaded(.watcher) ? .available : .unavailable),
                        endpoint: .available, now: now, pidCheck: { _ in .available })
                }, verify: {
                    guard try client.installed(.chrome), try client.loaded(.chrome),
                          try client.chromeProfilePath() == root.appendingPathComponent("chrome-profile").path else {
                        throw ControlError.unavailable("Fixture ownership failure.")
                    }
                })
            }, verifyActiveChrome: { _ in })
        try profiles.switchProfile()
        let data = root.appendingPathComponent("helper/data")
        try Data(#"{"pid":1234}"#.utf8).write(to: data.appendingPathComponent("watch.lock"))
        try Data(#"{"version":1,"state":"healthy","reason":"none","updated_at":"2026-11-29T08:00:00.000Z","last_healthy_at":null,"gap_started_at":null,"last_gap_duration_ms":null,"down_reported":false,"last_alert":{"down":0,"recovered":0}}"#.utf8)
            .write(to: data.appendingPathComponent("monitor-state.json"))
        try profiles.completeAfterSignIn()
        XCTAssertEqual(try profiles.journal()?.state, "complete")
        XCTAssertEqual(try LiveMigrationChecks(home: f.home, runner: f.runner).runtimeUpdateService()
            .preview(bundled: next).changedFiles, ["helper/cli.js"])
    }

    func testFreshSetupRecoversCompleteAgentStagingAndRefusesUnknownFiles() throws {
        let f = try fixture()
        for agent in Agent.allCases {
            try FileManager.default.removeItem(at: f.home.appendingPathComponent("Library/LaunchAgents/\(agent.rawValue).plist"))
        }
        f.runner.loaded.removeAll()
        let interrupted = FreshSetupService(home: f.home, runner: f.runner, captureProcesses: { _,_ in [] },
            verifyStopped: { _ in }, verifyStarted: { _,_,_ in }, validateConfig: { _,_,_ in },
            requireHealthy: { _ in }, chromeAvailable: { true }, verifyActiveChrome: { _ in },
            checkpoint: { if $0 == "agents" { throw MigrationError.failed("fixture interruption") } })
        XCTAssertThrowsError(try interrupted.provision(bundled: f.bundle, savedPath: nil, managedAdoptionApplied: false))
        XCTAssertEqual(InstallationInspector(home: f.home, savedPath: nil, managedAdoptionApplied: false).inspect(), .recovery(.freshSetup))
        let unknown = interrupted.root.appendingPathComponent("unknown")
        try Data("keep".utf8).write(to: unknown)
        XCTAssertThrowsError(try interrupted.resume())
        XCTAssertEqual(try Data(contentsOf: unknown), Data("keep".utf8))
        try FileManager.default.removeItem(at: unknown)
        let missing = f.home.appendingPathComponent("Library/LaunchAgents/\(Agent.watcher.rawValue).plist")
        try FileManager.default.removeItem(at: missing)
        try Data(#"{"targets":[]}"#.utf8).write(to: interrupted.root.appendingPathComponent("helper/config.json"))
        try interrupted.resume()
        XCTAssertEqual(try interrupted.journal()?.state, "awaiting_sign_in")
        XCTAssertTrue(try LaunchctlClient(checkout: interrupted.root, home: f.home, runner: f.runner).installed(.watcher))
    }

    func testFreshSetupResumesAfterFirstAgentWasCreated() throws {
        let f = try fixture()
        for agent in Agent.allCases {
            try FileManager.default.removeItem(at: f.home.appendingPathComponent("Library/LaunchAgents/\(agent.rawValue).plist"))
        }
        f.runner.loaded.removeAll()
        let setup = FreshSetupService(home: f.home, runner: f.runner, captureProcesses: { _,_ in [] },
            verifyStopped: { _ in }, verifyStarted: { _,_,_ in }, validateConfig: { _,_,_ in },
            requireHealthy: { _ in }, chromeAvailable: { true }, verifyActiveChrome: { _ in },
            checkpoint: { if $0 == "agent-\(Agent.chrome.rawValue)" { throw MigrationError.failed("fixture interruption") } })
        XCTAssertThrowsError(try setup.provision(bundled: f.bundle, savedPath: nil, managedAdoptionApplied: false))
        try setup.resume()
        XCTAssertEqual(try setup.journal()?.state, "awaiting_sign_in")
        XCTAssertEqual(f.runner.loaded, Set(Agent.allCases.map(\.rawValue)))
    }

    func testFreshSetupFailsClosedBeforeStagingAndWhenPortIsInUse() throws {
        let f = try fixture()
        for agent in Agent.allCases {
            try FileManager.default.removeItem(at: f.home.appendingPathComponent("Library/LaunchAgents/\(agent.rawValue).plist"))
        }
        f.runner.loaded.removeAll()
        let occupied = FreshSetupService(home: f.home, runner: f.runner, captureProcesses: { _,_ in [123] },
            verifyStopped: { _ in }, verifyStarted: { _,_,_ in }, validateConfig: { _,_,_ in },
            requireHealthy: { _ in }, chromeAvailable: { true }, verifyActiveChrome: { _ in })
        XCTAssertThrowsError(try occupied.provision(bundled: f.bundle, savedPath: nil, managedAdoptionApplied: false))
        XCTAssertFalse(FileManager.default.fileExists(atPath: occupied.root.path))
        let interrupted = FreshSetupService(home: f.home, runner: f.runner, captureProcesses: { _,_ in [] },
            verifyStopped: { _ in }, verifyStarted: { _,_,_ in }, validateConfig: { _,_,_ in },
            requireHealthy: { _ in }, chromeAvailable: { true }, verifyActiveChrome: { _ in },
            checkpoint: { if $0 == "journal" { throw MigrationError.failed("fixture interruption") } })
        XCTAssertThrowsError(try interrupted.provision(bundled: f.bundle, savedPath: nil, managedAdoptionApplied: false))
        XCTAssertEqual(InstallationInspector(home: f.home, savedPath: nil, managedAdoptionApplied: false).inspect(), .recovery(.freshSetup))
        XCTAssertThrowsError(try interrupted.resume())
        XCTAssertEqual(f.runner.loaded.count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: interrupted.root.appendingPathComponent("helper/config.json").path))
    }

    func testFreshSetupResumeRefusesNewListener() throws {
        let f = try fixture()
        for agent in Agent.allCases {
            try FileManager.default.removeItem(at: f.home.appendingPathComponent("Library/LaunchAgents/\(agent.rawValue).plist"))
        }
        f.runner.loaded.removeAll()
        var occupied = false
        let setup = FreshSetupService(home: f.home, runner: f.runner, captureProcesses: { _,_ in occupied ? [123] : [] },
            verifyStopped: { _ in }, verifyStarted: { _,_,_ in }, validateConfig: { _,_,_ in },
            requireHealthy: { _ in }, chromeAvailable: { true }, verifyActiveChrome: { _ in },
            checkpoint: { if $0 == "agents" { throw MigrationError.failed("fixture interruption") } })
        XCTAssertThrowsError(try setup.provision(bundled: f.bundle, savedPath: nil, managedAdoptionApplied: false))
        occupied = true
        XCTAssertThrowsError(try setup.resume())
        XCTAssertTrue(f.runner.loaded.isEmpty)
        XCTAssertEqual(try setup.journal()?.state, "pending")
    }
    func testFreshSetupDoesNotAdvanceWhenChromeCannotBeVerified() throws {
        let f = try fixture()
        for agent in Agent.allCases {
            try FileManager.default.removeItem(at: f.home.appendingPathComponent("Library/LaunchAgents/\(agent.rawValue).plist"))
        }
        f.runner.loaded.removeAll()
        let setup = FreshSetupService(home: f.home, runner: f.runner, captureProcesses: { _,_ in [] },
            verifyStopped: { _ in }, verifyStarted: { _,_,_ in }, validateConfig: { _,_,_ in },
            requireHealthy: { _ in }, chromeAvailable: { true },
            verifyActiveChrome: { _ in throw ControlError.unavailable("fixture") })
        XCTAssertThrowsError(try setup.provision(bundled: f.bundle, savedPath: nil, managedAdoptionApplied: false))
        XCTAssertEqual(try setup.journal()?.state, "pending")
    }

    func testRuntimeUpdateWaitsForProfileSignInAndPreservesProfile() throws {
        let f = try fixture()
        let migration = service(f)
        try migration.migrate(source: f.source, bundled: f.bundle)
        let profiles = ProfileSwitchService(home: f.home, runner: f.runner, captureProcesses: { _,_ in [] },
            verifyStopped: { _ in }, verifyStarted: { _,_,_ in }, requireHealthy: { _ in }, verifyActiveChrome: { _ in })
        try profiles.switchProfile()
        let next = try updatedBundle(f)
        let update = updater(f)
        XCTAssertThrowsError(try update.preview(bundled: next))
        try profiles.completeAfterSignIn()
        try update.update(bundled: next, approved: update.preview(bundled: next))
        XCTAssertEqual(try LaunchctlClient(checkout: migration.destination, home: f.home, runner: f.runner).chromeProfilePath(),
                       migration.destination.appendingPathComponent("chrome-profile").path)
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
            if failedCommand == "bootout" { f.runner.refusedBootouts = 4 } else { f.runner.failNext = failedCommand }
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
    private func updatedBundle(_ f: Fixture, marker: String = "") throws -> URL {
        let next = f.bundle.deletingLastPathComponent().appendingPathComponent("updated-bundle" + marker)
        try FileManager.default.copyItem(at: f.bundle, to: next)
        let cli = Data("updated backend\(marker)".utf8)
        try cli.write(to: next.appendingPathComponent("helper/cli.js"))
        let url = next.appendingPathComponent("manifest.json")
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var files = try XCTUnwrap(object["files"] as? [String: String])
        files["helper/cli.js"] = SHA256.hash(data: cli).map { String(format: "%02x", $0) }.joined()
        object["files"] = files
        object["bundle"] = String(repeating: marker.isEmpty ? "b" : "d", count: 64)
        object["historySchema"] = 2
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        return next
    }
    private func updater(_ f: Fixture, started: @escaping (URL, WatcherSnapshot, Date) throws -> Void = { _,_,_ in },
                         healthy: @escaping (URL) throws -> Void = { _ in },
                         progress: UpdateProgressReporter = UpdateProgressReporter()) -> RuntimeUpdateService {
        RuntimeUpdateService(home: f.home, runner: f.runner, captureProcesses: { _,_ in [] }, verifyStopped: { _ in },
                             verifyStarted: started, validateConfig: { _,_,_ in }, requireHealthy: healthy, progress: progress,
                             pause: { _ in })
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
    func testRuntimeUpdateToleratesChromeUpdatedWhileRunningOnlyAtTheEarlyGate() throws {
        let f = try fixture()
        let migration = service(f)
        try migration.migrate(source: f.source, bundled: f.bundle)
        let next = try updatedBundle(f)
        var calls = 0
        let update = updater(f, healthy: { _ in
            calls += 1
            if calls == 1 { throw ControlError.unavailable(ChromeListenerIdentity.updatedWhileRunningMessage) }
        })
        try update.update(bundled: next, approved: update.preview(bundled: next))
        XCTAssertEqual(try update.journal()?.state, "complete")
        XCTAssertEqual(calls, 2)
    }
    func testRuntimeUpdateStillRefusesOtherUnhealthyStatesAndStaleChromeAfterRestart() throws {
        let f = try fixture()
        let migration = service(f)
        try migration.migrate(source: f.source, bundled: f.bundle)
        let next = try updatedBundle(f)
        let refused = updater(f, healthy: { _ in throw ControlError.unavailable("The debugging listener is not the expected Chrome executable.") })
        XCTAssertThrowsError(try refused.update(bundled: next, approved: refused.preview(bundled: next)))
        XCTAssertNil(try refused.journal())
        var calls = 0
        let stillStale = updater(f, healthy: { _ in
            calls += 1
            if calls <= 2 { throw ControlError.unavailable(ChromeListenerIdentity.updatedWhileRunningMessage) }
        })
        XCTAssertThrowsError(try stillStale.update(bundled: next, approved: stillStale.preview(bundled: next)))
        XCTAssertEqual(try stillStale.journal()?.state, "rolled_back")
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
                if stops >= 2 { throw MigrationError.failed("simulated recovery interruption") }
            },
            verifyStarted: { _,_,_ in }, validateConfig: { _,_,_ in }, requireHealthy: { _ in },
            checkpoint: { point in
                if point == "plist-\(Agent.chrome.rawValue)" { throw MigrationError.failed("simulated switch interruption") }
            }, pause: { _ in })
        XCTAssertThrowsError(try update.update(bundled: next, approved: update.preview(bundled: next)))
        XCTAssertEqual(try update.journal()?.state, "pending")
        try updater(f).recover()
        XCTAssertEqual(try update.journal()?.state, "rolled_back")
        XCTAssertEqual(f.runner.loaded.count, 2)
        XCTAssertNoThrow(try LaunchctlClient(checkout: migration.destination, home: f.home, runner: f.runner).verifyExecution())
    }

    private func autoUpdater(_ f: Fixture, build: Int = 8, started: @escaping (URL, WatcherSnapshot, Date) throws -> Void = { _,_,_ in },
                             healthy: @escaping (URL) throws -> Void = { _ in },
                             progress: UpdateProgressReporter = UpdateProgressReporter()) -> AutoRuntimeUpdater {
        AutoRuntimeUpdater(service: updater(f, started: started, healthy: healthy, progress: progress), appBuild: build,
                           appVersion: "1.3.\(build - 5)")
    }
    private func installedManifest(_ f: Fixture) throws -> Data {
        try Data(contentsOf: updater(f).root.appendingPathComponent("runtime/manifest.json"))
    }
    func testAutoRuntimeUpdateAppliesOnceThenIsUpToDate() throws {
        let f = try fixture()
        try service(f).migrate(source: f.source, bundled: f.bundle)
        let next = try updatedBundle(f)
        let auto = autoUpdater(f)
        XCTAssertEqual(auto.run(bundled: next), .updated)
        XCTAssertEqual(try installedManifest(f), try Data(contentsOf: next.appendingPathComponent("manifest.json")))
        XCTAssertEqual(try updater(f).journal()?.state, "complete")
        let notice = try XCTUnwrap(AutoRuntimeNotice.read(root: auto.service.root, appBuild: 8))
        XCTAssertEqual(notice.kind, .updated)
        XCTAssertTrue(notice.message.hasPrefix("Updated background helper to 1.3.3"))
        XCTAssertNil(AutoRuntimeNotice.read(root: auto.service.root, appBuild: 9))
        f.runner.calls.removeAll()
        XCTAssertEqual(auto.run(bundled: next), .upToDate)
        XCTAssertTrue(f.runner.calls.isEmpty)
    }
    func testAutoRuntimeUpdateDoesNothingWhenVersionsMatch() throws {
        let f = try fixture()
        try service(f).migrate(source: f.source, bundled: f.bundle)
        f.runner.calls.removeAll()
        XCTAssertEqual(autoUpdater(f).run(bundled: f.bundle), .upToDate)
        XCTAssertTrue(f.runner.calls.isEmpty)
        XCTAssertNil(try updater(f).journal())
    }
    func testAutoRuntimeUpdateRollsBackAndNeverRetriesTheSameRuntime() throws {
        let f = try fixture()
        try service(f).migrate(source: f.source, bundled: f.bundle)
        let next = try updatedBundle(f)
        let old = try installedManifest(f)
        var starts = 0
        let failing = autoUpdater(f, started: { _,_,_ in
            starts += 1
            if starts == 1 { throw MigrationError.failed("simulated startup failure") }
        })
        XCTAssertEqual(failing.run(bundled: next), .failed(rolledBack: true))
        XCTAssertEqual(try updater(f).journal()?.state, "rolled_back")
        XCTAssertEqual(try installedManifest(f), old)
        XCTAssertEqual(f.runner.loaded.count, 2)
        let notice = try XCTUnwrap(AutoRuntimeNotice.read(root: failing.service.root, appBuild: 8))
        XCTAssertEqual(notice.kind, .failed)
        f.runner.calls.removeAll()
        XCTAssertEqual(autoUpdater(f).run(bundled: next), .notNeeded)
        XCTAssertTrue(f.runner.calls.isEmpty)
        XCTAssertEqual(try installedManifest(f), old)
        // The manual path still works, and a matching runtime hides the failure notice.
        let manual = updater(f)
        try manual.update(bundled: next, approved: manual.preview(bundled: next))
        XCTAssertNil(AutoRuntimeNotice.read(root: failing.service.root, appBuild: 8))
    }
    func testAutoRuntimeUpdateWaitsWhenMonitoringIsNotHealthy() throws {
        let f = try fixture()
        try service(f).migrate(source: f.source, bundled: f.bundle)
        let next = try updatedBundle(f)
        let old = try installedManifest(f)
        f.runner.calls.removeAll()
        XCTAssertEqual(autoUpdater(f, healthy: { _ in throw MigrationError.failed("not healthy") }).run(bundled: next), .notReady)
        XCTAssertTrue(f.runner.calls.isEmpty)
        XCTAssertEqual(try installedManifest(f), old)
        XCTAssertNil(AutoRuntimeNotice.read(root: updater(f).root, appBuild: 8))
        XCTAssertEqual(autoUpdater(f).run(bundled: next), .updated)
    }
    func testAutoRuntimeUpdateSkipsDuringUnfinishedSetupAndForOlderApps() throws {
        let f = try fixture()
        try service(f).migrate(source: f.source, bundled: f.bundle)
        let next = try updatedBundle(f)
        let old = try installedManifest(f)
        let root = updater(f).root
        try JSONSerialization.data(withJSONObject: ["version": 1, "state": "pending"]).write(to: root.appendingPathComponent("fresh-setup.json"))
        f.runner.calls.removeAll()
        XCTAssertEqual(autoUpdater(f).run(bundled: next), .notReady)
        XCTAssertTrue(f.runner.calls.isEmpty)
        try FileManager.default.removeItem(at: root.appendingPathComponent("fresh-setup.json"))
        // A newer build already handled this install; an older app must not roll the helper back.
        let store = AutoRuntimeStateStore(root: root)
        let other = String(repeating: "c", count: 64)
        XCTAssertTrue(store.write(appBuild: 9, appVersion: "1.3.4", target: other, outcome: "updated", now: Date()))
        XCTAssertEqual(autoUpdater(f, build: 8).run(bundled: next), .notNeeded)
        XCTAssertEqual(try installedManifest(f), old)
    }
    func testAutoRuntimeUpdateExplainsEveryDecision() throws {
        let f = try fixture()
        try service(f).migrate(source: f.source, bundled: f.bundle)
        let next = try updatedBundle(f)
        let root = updater(f).root
        XCTAssertTrue(autoUpdater(f).evaluate(bundled: f.bundle).reason.hasPrefix("Up to date"))
        let unhealthy = autoUpdater(f, healthy: { _ in throw MigrationError.failed("not healthy") }).evaluate(bundled: next)
        XCTAssertEqual(unhealthy.outcome, .notReady)
        XCTAssertTrue(unhealthy.reason.hasPrefix("Waiting: monitoring has not reported"))
        try JSONSerialization.data(withJSONObject: ["version": 1, "state": "pending"]).write(to: root.appendingPathComponent("fresh-setup.json"))
        let setup = autoUpdater(f).evaluate(bundled: next)
        XCTAssertEqual(setup.outcome, .notReady)
        XCTAssertTrue(setup.reason.hasPrefix("Waiting: Finish the first setup"))
        try FileManager.default.removeItem(at: root.appendingPathComponent("fresh-setup.json"))
        let applied = autoUpdater(f).evaluate(bundled: next)
        XCTAssertEqual(applied.outcome, .updated)
        XCTAssertTrue(applied.reason.hasPrefix("Updated"))
        for report in [unhealthy, setup, applied] {
            XCTAssertFalse(report.reason.contains("/"), "reasons must not contain paths")
            XCTAssertFalse(report.reason.contains(NSHomeDirectory()))
        }
        let older = autoUpdater(f, build: 7).evaluate(bundled: f.bundle)
        XCTAssertEqual(older.outcome, .notNeeded)
        XCTAssertTrue(older.reason.hasPrefix("Skipped: a newer app build"))
    }
    func testAutoRuntimeUpdateAfterSparkleRelaunchWithRuntimeUpdatedByHandBefore() throws {
        // 1.3.2 installed and its runtime applied by hand (a completed journal, no auto record); 1.3.3 ships the same runtime.
        let f = try fixture()
        try service(f).migrate(source: f.source, bundled: f.bundle)
        let bundle132 = try updatedBundle(f)
        let manual = updater(f)
        try manual.update(bundled: bundle132, approved: manual.preview(bundled: bundle132))
        XCTAssertEqual(try manual.journal()?.state, "complete")
        f.runner.calls.removeAll()
        let relaunch = autoUpdater(f, build: 8).evaluate(bundled: bundle132)
        XCTAssertEqual(relaunch.outcome, .upToDate)
        XCTAssertTrue(f.runner.calls.isEmpty)
        XCTAssertNil(AutoRuntimeNotice.read(root: manual.root, appBuild: 8))
    }
    func testAutoRuntimeUpdateAfterSparkleRelaunchRetriesUntilHealthyThenStops() throws {
        // The old runtime is installed (manual update at an earlier journal state "complete"), the new app starts while
        // monitoring is still warming up, and later checks (separate updater instances, as after relaunches) succeed.
        let f = try fixture()
        try service(f).migrate(source: f.source, bundled: f.bundle)
        let bundle132 = try updatedBundle(f)
        let manual = updater(f)
        try manual.update(bundled: bundle132, approved: manual.preview(bundled: bundle132))
        let bundle133 = try updatedBundle(f, marker: "1.3.3")
        XCTAssertEqual(autoUpdater(f, healthy: { _ in throw MigrationError.failed("warming up") }).run(bundled: bundle133), .notReady)
        XCTAssertEqual(autoUpdater(f, healthy: { _ in throw MigrationError.failed("warming up") }).run(bundled: bundle133), .notReady)
        XCTAssertFalse(AutoRuntimeStateStore(root: manual.root).read().present)
        XCTAssertEqual(autoUpdater(f).run(bundled: bundle133), .updated)
        XCTAssertEqual(try installedManifest(f), try Data(contentsOf: bundle133.appendingPathComponent("manifest.json")))
        f.runner.calls.removeAll()
        XCTAssertEqual(autoUpdater(f).run(bundled: bundle133), .upToDate)
        XCTAssertTrue(f.runner.calls.isEmpty)
        XCTAssertEqual(AutoRuntimeNotice.read(root: manual.root, appBuild: 8)?.kind, .updated)
    }

    // MARK: Finalizing update screen

    private final class StateLog: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [FinalizingState] = []
        func add(_ value: FinalizingState) { lock.withLock { values.append(value) } }
        var all: [FinalizingState] { lock.withLock { values } }
    }

    func testFinalizingProgressIsMonotonicWalksEveryStageAndReachesFullOnlyWhenDone() throws {
        let f = try fixture()
        try service(f).migrate(source: f.source, bundled: f.bundle)
        let next = try updatedBundle(f)
        let log = StateLog()
        let finalizing = FinalizingUpdate(version: "1.3.5") { log.add($0) }
        let auto = autoUpdater(f, progress: finalizing.progress)
        XCTAssertTrue(auto.needsUpdate(bundled: next))
        XCTAssertEqual(finalizing.run(updater: auto, bundled: next).outcome, .updated)
        let states = log.all
        XCTAssertGreaterThan(states.count, 10)
        XCTAssertEqual(states.map(\.fraction), states.map(\.fraction).sorted())
        let last = try XCTUnwrap(states.last)
        XCTAssertEqual(last.phase, .finished)
        XCTAssertEqual(last.fraction, 1)
        let firstFull = try XCTUnwrap(states.firstIndex { $0.fraction >= 1 })
        XCTAssertEqual(states[firstFull].step, "Update finished")
        XCTAssertTrue(states[..<firstFull].allSatisfy { $0.fraction < 1 && $0.phase == .running })
        let steps = Set(states.map(\.step))
        for stage in UpdateStage.allCases { XCTAssertTrue(steps.contains(stage.title), stage.title) }
        XCTAssertEqual(UpdateStage.allCases.reduce(0) { $0 + $1.weight }, 1, accuracy: 1e-9)
        XCTAssertEqual(try installedManifest(f), try Data(contentsOf: next.appendingPathComponent("manifest.json")))
        XCTAssertEqual(finalizing.state.version, "1.3.5")
    }

    func testFinalizingProgressReporterIgnoresBackwardsAndEarlyFullValues() {
        let reporter = UpdateProgressReporter()
        reporter.report(.swapping, 0.5)
        let mid = reporter.current.fraction
        reporter.report(.preparing, 1)
        reporter.report(.swapping, 0.1)
        XCTAssertEqual(reporter.current.fraction, mid)
        reporter.report(.verifying, 1)
        XCTAssertLessThan(reporter.current.fraction, 1)
        XCTAssertFalse(reporter.current.complete)
        reporter.note("Restoring")
        XCTAssertEqual(reporter.current.fraction, UpdateStage.verifying.offset + UpdateStage.verifying.weight, accuracy: 0.011)
        reporter.finish()
        XCTAssertEqual(reporter.current.fraction, 1)
        XCTAssertTrue(reporter.current.complete)
    }

    func testFinalizingNeedsNoScreenWhenVersionsMatchOrAlreadyAttempted() throws {
        let f = try fixture()
        try service(f).migrate(source: f.source, bundled: f.bundle)
        XCTAssertFalse(autoUpdater(f).needsUpdate(bundled: f.bundle))
        let next = try updatedBundle(f)
        XCTAssertTrue(autoUpdater(f).needsUpdate(bundled: next))
        XCTAssertFalse(AutoRuntimeUpdater(service: updater(f), appBuild: 0, appVersion: "1.3.5").needsUpdate(bundled: next))
        var starts = 0
        XCTAssertEqual(autoUpdater(f, started: { _,_,_ in
            starts += 1
            if starts == 1 { throw MigrationError.failed("boom") }
        }).run(bundled: next), .failed(rolledBack: true))
        XCTAssertFalse(autoUpdater(f).needsUpdate(bundled: next))
    }

    func testFinalizingFailureRollsBackKeepsBarHonestAndOffersContinue() throws {
        let f = try fixture()
        try service(f).migrate(source: f.source, bundled: f.bundle)
        let next = try updatedBundle(f)
        let old = try installedManifest(f)
        var starts = 0
        let log = StateLog()
        let finalizing = FinalizingUpdate(version: "1.3.5") { log.add($0) }
        let auto = autoUpdater(f, started: { _,_,_ in
            starts += 1
            if starts == 1 { throw MigrationError.failed("simulated startup failure") }
        }, progress: finalizing.progress)
        XCTAssertEqual(finalizing.run(updater: auto, bundled: next).outcome, .failed(rolledBack: true))
        XCTAssertEqual(try installedManifest(f), old)
        let state = finalizing.state
        XCTAssertEqual(state.phase, .failed)
        XCTAssertTrue(state.canContinue)
        XCTAssertLessThan(state.fraction, 1)
        XCTAssertTrue(state.message.contains("previous helper was restored"))
        XCTAssertFalse(state.message.contains("/"))
        let fractions = log.all.map(\.fraction)
        XCTAssertEqual(fractions, fractions.sorted())
        XCTAssertTrue(log.all.contains { $0.step.hasPrefix("Something went wrong") })
        XCTAssertFalse(autoUpdater(f).needsUpdate(bundled: next))
    }

    func testFinalizingTimeoutOffersContinueButTheUpdateStillConcludes() throws {
        let f = try fixture()
        try service(f).migrate(source: f.source, bundled: f.bundle)
        let next = try updatedBundle(f)
        let log = StateLog()
        let finalizing = FinalizingUpdate(version: "1.3.5") { log.add($0) }
        var timedOutMidRun: FinalizingState?
        let auto = autoUpdater(f, started: { _,_,_ in
            finalizing.timeOut()
            timedOutMidRun = finalizing.state
        }, progress: finalizing.progress)
        XCTAssertEqual(finalizing.run(updater: auto, bundled: next).outcome, .updated)
        let mid = try XCTUnwrap(timedOutMidRun)
        XCTAssertEqual(mid.phase, .timedOut)
        XCTAssertTrue(mid.canContinue)
        XCTAssertLessThan(mid.fraction, 1)
        XCTAssertEqual(finalizing.state.phase, .finished)
        finalizing.timeOut()
        XCTAssertEqual(finalizing.state.phase, .finished)
        XCTAssertEqual(log.all.map(\.fraction), log.all.map(\.fraction).sorted())
    }

    func testFinalizingWaitsForHealthButGivesUpAndNeverTrapsTheUser() throws {
        let f = try fixture()
        try service(f).migrate(source: f.source, bundled: f.bundle)
        let next = try updatedBundle(f)
        var clock = Date(timeIntervalSince1970: 1_000)
        var probes = 0
        var sleeps = 0
        let finalizing = FinalizingUpdate(version: "1.3.5")
        let auto = autoUpdater(f, healthy: { _ in probes += 1; throw MigrationError.failed("warming up") },
                               progress: finalizing.progress)
        let report = finalizing.run(updater: auto, bundled: next, waitBudget: 10, retryEvery: 3,
                                    now: { clock }, sleep: { clock = clock.addingTimeInterval($0); sleeps += 1 })
        XCTAssertEqual(report.outcome, .notReady)
        XCTAssertEqual(sleeps, 4)
        XCTAssertEqual(probes, 5)
        XCTAssertEqual(finalizing.state.phase, .failed)
        XCTAssertTrue(finalizing.state.canContinue)
        XCTAssertFalse(AutoRuntimeStateStore(root: updater(f).root).read().present)
        // Becoming healthy during the wait applies the update.
        var calls = 0
        let second = FinalizingUpdate(version: "1.3.5")
        let eventually = autoUpdater(f, healthy: { _ in calls += 1; if calls <= 2 { throw MigrationError.failed("warming up") } },
                                     progress: second.progress)
        XCTAssertEqual(second.run(updater: eventually, bundled: next, waitBudget: 60, retryEvery: 1,
                                  now: { clock }, sleep: { clock = clock.addingTimeInterval($0) }).outcome, .updated)
        XCTAssertEqual(second.state.phase, .finished)
    }

    func testFinalizingDoesNotWaitForRefusalsSuchAsAnUnfinishedSetup() throws {
        let f = try fixture()
        try service(f).migrate(source: f.source, bundled: f.bundle)
        let next = try updatedBundle(f)
        let root = updater(f).root
        try JSONSerialization.data(withJSONObject: ["version": 1, "state": "pending"]).write(to: root.appendingPathComponent("fresh-setup.json"))
        var sleeps = 0
        let finalizing = FinalizingUpdate(version: "1.3.5")
        let report = finalizing.run(updater: autoUpdater(f, progress: finalizing.progress), bundled: next, waitBudget: 90,
                                    sleep: { _ in sleeps += 1 })
        XCTAssertEqual(report.outcome, .notReady)
        XCTAssertEqual(sleeps, 0)
        XCTAssertTrue(report.reason.hasPrefix("Waiting:"))
        XCTAssertEqual(finalizing.state.phase, .failed)
    }

    // MARK: Fresh 1.3.2 install updated to the bundled helper on a slow machine

    private func slowUpdater(_ f: Fixture, stopFailures: Int, pause: @escaping (TimeInterval) -> Void = { _ in },
                             progress: UpdateProgressReporter = UpdateProgressReporter()) -> AutoRuntimeUpdater {
        var calls = 0
        let service = RuntimeUpdateService(home: f.home, runner: f.runner, captureProcesses: { _,_ in [] },
                                           verifyStopped: { _ in
                                               calls += 1
                                               if calls <= stopFailures { throw MigrationError.failed("Prior watcher or Chrome processes did not stop within 45 seconds.") }
                                           },
                                           verifyStarted: { _,_,_ in }, validateConfig: { _,_,_ in }, requireHealthy: { _ in },
                                           progress: progress, pause: pause)
        return AutoRuntimeUpdater(service: service, appBuild: 10, appVersion: "1.3.5")
    }

    func testSlowChromeShutdownTimingOutBootoutDoesNotFailTheUpdate() throws {
        let f = try fixture()
        try service(f).migrate(source: f.source, bundled: f.bundle)
        let next = try updatedBundle(f)
        f.runner.timedOutBootouts = 2
        XCTAssertEqual(slowUpdater(f, stopFailures: 0).run(bundled: next), .updated)
        XCTAssertEqual(try installedManifest(f), try Data(contentsOf: next.appendingPathComponent("manifest.json")))
    }

    func testTransientStopFailureIsRestoredByRetryingAndReportsWhereItStopped() throws {
        // The first stop check fails (slow shutdown) and so does the first restore attempt; the second restore works.
        let f = try fixture()
        try service(f).migrate(source: f.source, bundled: f.bundle)
        let next = try updatedBundle(f)
        let old = try installedManifest(f)
        var pauses = 0
        let finalizing = FinalizingUpdate(version: "1.3.5")
        let auto = slowUpdater(f, stopFailures: 2, pause: { if $0 == RuntimeUpdateService.recoveryPause { pauses += 1 } }, progress: finalizing.progress)
        let report = finalizing.run(updater: auto, bundled: next)
        XCTAssertEqual(report.outcome, .failed(rolledBack: true))
        XCTAssertEqual(pauses, 1)
        XCTAssertEqual(try updater(f).journal()?.state, "rolled_back")
        XCTAssertEqual(try installedManifest(f), old)
        XCTAssertTrue(report.reason.contains("while stopping agents: the old processes did not stop in time"), report.reason)
        XCTAssertTrue(finalizing.state.message.contains("It stopped while stopping agents"))
        XCTAssertFalse(report.reason.contains(f.home.path))
    }

    func testRestoreThatKeepsFailingNamesTheStageAndTheRestoreProblem() throws {
        let f = try fixture()
        try service(f).migrate(source: f.source, bundled: f.bundle)
        let next = try updatedBundle(f)
        var pauses = 0
        let finalizing = FinalizingUpdate(version: "1.3.5")
        let auto = slowUpdater(f, stopFailures: 99, pause: { if $0 == RuntimeUpdateService.recoveryPause { pauses += 1 } }, progress: finalizing.progress)
        let report = finalizing.run(updater: auto, bundled: next)
        XCTAssertEqual(report.outcome, .failed(rolledBack: false))
        XCTAssertEqual(pauses, RuntimeUpdateService.recoveryAttempts - 1)
        XCTAssertEqual(try updater(f).journal()?.state, "pending")
        XCTAssertTrue(report.reason.hasPrefix("Failed: the update was interrupted while stopping agents"), report.reason)
        XCTAssertTrue(report.reason.contains("restoring then stopped because the old processes did not stop in time"), report.reason)
        XCTAssertTrue(finalizing.state.message.contains("Use Recover runtime update"))
        XCTAssertTrue(finalizing.state.message.contains("It stopped while stopping agents"))
        // The manual Recover action still finishes the restore once the machine has caught up.
        try slowUpdater(f, stopFailures: 0).service.recover()
        XCTAssertEqual(try updater(f).journal()?.state, "rolled_back")
    }

    func testFailureBeforeAnythingChangesIsDescribedByStage() throws {
        let f = try fixture()
        try service(f).migrate(source: f.source, bundled: f.bundle)
        let next = try updatedBundle(f)
        let reporter = UpdateProgressReporter()
        let service = RuntimeUpdateService(home: f.home, runner: f.runner, captureProcesses: { _,_ in [] }, verifyStopped: { _ in },
                                           verifyStarted: { _,_,_ in }, validateConfig: { _,_,_ in throw ValidationFailure(code: "x", message: "/private/path", exitCode: 1, stdoutSummary: "", stderrSummary: "") },
                                           requireHealthy: { _ in }, progress: reporter)
        let report = AutoRuntimeUpdater(service: service, appBuild: 10, appVersion: "1.3.5").evaluate(bundled: next)
        XCTAssertEqual(report.outcome, .failed(rolledBack: true))
        XCTAssertTrue(report.reason.contains("the configuration check failed"), report.reason)
        XCTAssertFalse(report.reason.contains("/private/path"))
    }

    // MARK: launchd refuses or is not settled yet (the first automatic update right after the app launches)

    func testBootoutRefusedWhileAgentsAreStillStartingIsRetriedUntilLaunchdAccepts() throws {
        let f = try fixture()
        try service(f).migrate(source: f.source, bundled: f.bundle)
        let next = try updatedBundle(f)
        f.runner.refusedBootouts = 3
        XCTAssertEqual(slowUpdater(f, stopFailures: 0).run(bundled: next), .updated)
        XCTAssertEqual(try installedManifest(f), try Data(contentsOf: next.appendingPathComponent("manifest.json")))
        XCTAssertGreaterThanOrEqual(f.runner.bootoutAttempts, 4)
    }

    func testAgentThatIsAlreadyGoneAfterARefusedBootoutCountsAsStopped() throws {
        let f = try fixture()
        try service(f).migrate(source: f.source, bundled: f.bundle)
        let client = LaunchctlClient(checkout: updater(f).root, home: f.home, runner: f.runner, pause: { _ in })
        f.runner.bootoutAttempts = 0
        f.runner.loaded.remove(Agent.chrome.rawValue)
        f.runner.refusedBootouts = 1
        XCTAssertNoThrow(try client.bootout(.chrome))
        XCTAssertEqual(f.runner.bootoutAttempts, 1)
    }

    func testPermanentlyRefusedBootoutRollsBackAndNamesTheExitCode() throws {
        let f = try fixture()
        try service(f).migrate(source: f.source, bundled: f.bundle)
        let next = try updatedBundle(f)
        let old = try installedManifest(f)
        // The update's four asks are refused; launchd calms down by the time the restore runs.
        f.runner.refusedBootouts = 4
        let finalizing = FinalizingUpdate(version: "1.3.5")
        let report = finalizing.run(updater: slowUpdater(f, stopFailures: 0, progress: finalizing.progress), bundled: next)
        XCTAssertEqual(report.outcome, .failed(rolledBack: true))
        XCTAssertEqual(try updater(f).journal()?.state, "rolled_back")
        XCTAssertEqual(try installedManifest(f), old)
        XCTAssertTrue(report.reason.contains("while stopping agents: launchd refused to stop an agent (launchctl exit code 5, 4 tries)"), report.reason)
        XCTAssertTrue(finalizing.state.message.contains("launchctl exit code 5"), finalizing.state.message)
        XCTAssertFalse(report.reason.contains(f.home.path))
        XCTAssertEqual(f.runner.loaded.count, 2)
    }

    func testAutomaticUpdateWaitsForAgentsThatAreStillStartingAndDoesNotUseUpTheAttempt() throws {
        let f = try fixture()
        try service(f).migrate(source: f.source, bundled: f.bundle)
        let next = try updatedBundle(f)
        // Far longer than one check can wait: the agents never settle.
        f.runner.bootoutAttempts = 0
        f.runner.startingPolls = 10_000
        let auto = slowUpdater(f, stopFailures: 0)
        let first = auto.evaluate(bundled: next)
        XCTAssertEqual(first.outcome, .notReady)
        XCTAssertTrue(first.waitable)
        XCTAssertTrue(first.reason.contains("still starting or restarting"), first.reason)
        XCTAssertEqual(f.runner.bootoutAttempts, 0)
        XCTAssertFalse(AutoRuntimeStateStore(root: updater(f).root).read().present)
        // Once they settle the same bundled helper is applied.
        f.runner.startingPolls = 5
        XCTAssertEqual(auto.run(bundled: next), .updated)
    }

    func testAgentsThatKeepChangingProcessIdAreNotStable() throws {
        let f = try fixture()
        try service(f).migrate(source: f.source, bundled: f.bundle)
        let client = LaunchctlClient(checkout: updater(f).root, home: f.home, runner: f.runner, pause: { _ in })
        XCTAssertTrue(client.agentsAreStable())
        f.runner.flappingPids = true
        XCTAssertFalse(client.agentsAreStable())
    }
}
