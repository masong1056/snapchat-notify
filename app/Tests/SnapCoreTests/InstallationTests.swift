import XCTest
@testable import SnapCore

final class InstallationTests: XCTestCase {
    private func home() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("snap-install-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func inspect(_ home: URL, saved: URL? = nil, adopted: Bool = false) -> InstallationAssessment {
        InstallationInspector(home: home, savedPath: saved?.path, managedAdoptionApplied: adopted).inspect()
    }

    private func checkout(_ root: URL, managed: Bool = false, config: String? = #"{"targetName":"Example"}"#) throws {
        let helper = root.appendingPathComponent("helper")
        let code = managed ? root.appendingPathComponent("runtime/helper") : helper
        try FileManager.default.createDirectory(at: helper, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: code, withIntermediateDirectories: true)
        try Data("// fixture".utf8).write(to: code.appendingPathComponent("cli.js"))
        if let config { try Data(config.utf8).write(to: helper.appendingPathComponent("config.json")) }
    }

    private func assertExisting(_ assessment: InstallationAssessment, _ path: URL, file: StaticString = #filePath, line: UInt = #line) {
        guard case .existing(let actual) = assessment else {
            XCTFail("Expected existing installation, got \(assessment)", file: file, line: line); return
        }
        XCTAssertEqual(actual.path, path.standardizedFileURL.path, file: file, line: line)
    }

    private func journal(home: URL, state: String, source: URL) throws {
        let root = home.appendingPathComponent("Library/Application Support/SnapchatNotify")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let value = MigrationJournal(version: 1, source: source.path, oldHashes: ["a": "x", "b": "x"],
                                     newHashes: ["a": "y", "b": "y"], oldModes: ["a": 0o600, "b": 0o600],
                                     state: state)
        try JSONEncoder().encode(value).write(to: root.appendingPathComponent("migration.json"))
    }

    func testFreshDetectionIsReadOnlyAndSetupRequiresReview() throws {
        let root = try home()
        XCTAssertEqual(inspect(root), .fresh)
        XCTAssertEqual(inspect(root.appendingPathComponent("missing")), .uncertain)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])
        let presentation = SetupPresentation(assessment: .fresh)
        XCTAssertTrue(presentation.message.contains("Review the setup"))
    }

    func testGuidedSetupRoutingPreservesRecoveryPriority() {
        let existing = InstallationAssessment.existing(URL(fileURLWithPath: "/tmp/example"))
        XCTAssertTrue(GuidedSetupRouting.isActive(assessment: .fresh, freshAwaitingSignIn: false, profileAwaitingSignIn: false))
        XCTAssertTrue(GuidedSetupRouting.isActive(assessment: .recovery(.freshSetup), freshAwaitingSignIn: false, profileAwaitingSignIn: false))
        XCTAssertTrue(GuidedSetupRouting.isActive(assessment: existing, freshAwaitingSignIn: true, profileAwaitingSignIn: false))
        XCTAssertTrue(GuidedSetupRouting.isActive(assessment: existing, freshAwaitingSignIn: false, profileAwaitingSignIn: true))
        XCTAssertFalse(GuidedSetupRouting.isActive(assessment: existing, freshAwaitingSignIn: false, profileAwaitingSignIn: false))
        for assessment in [InstallationAssessment.uncertain, .incomplete(nil), .recovery(.runtimeUpdate),
                           .recovery(.profileSwitch), .recovery(.migration), .recovery(.needsReview)] {
            XCTAssertFalse(GuidedSetupRouting.isActive(assessment: assessment, freshAwaitingSignIn: true, profileAwaitingSignIn: true))
        }
    }

    func testGuidedSetupRoutesThroughOptionalShortcutBeforeFinished() {
        XCTAssertEqual(GuidedSetupRouting.stage(signingIn: false, connectionChecked: false, personComplete: false, finished: false), .welcome)
        XCTAssertEqual(GuidedSetupRouting.stage(signingIn: true, connectionChecked: false, personComplete: false, finished: false), .signIn)
        XCTAssertEqual(GuidedSetupRouting.stage(signingIn: true, connectionChecked: true, personComplete: false, finished: false), .person)
        XCTAssertEqual(GuidedSetupRouting.stage(signingIn: true, connectionChecked: true, personComplete: true, finished: false), .shortcut)
        XCTAssertEqual(GuidedSetupRouting.stage(signingIn: true, connectionChecked: false, personComplete: true, finished: false), .signIn)
        XCTAssertEqual(GuidedSetupRouting.stage(signingIn: false, connectionChecked: true, personComplete: true, finished: true), .finished)
    }

    func testNoticeDismissalsFollowConditionChangesAndCanBeRestored() {
        var notices = NoticeDismissals()
        notices.dismiss("monitor", signature: "down")
        notices.dismiss("discovery", signature: "active")
        XCTAssertTrue(notices.isDismissed("monitor", signature: "down"))
        XCTAssertFalse(notices.isDismissed("monitor", signature: "degraded"))
        notices.reconcile(["monitor": "degraded", "discovery": "active"])
        XCTAssertFalse(notices.isDismissed("monitor", signature: "down"))
        XCTAssertTrue(notices.isDismissed("discovery", signature: "active"))
        notices.reconcile([:])
        XCTAssertFalse(notices.isDismissed("discovery", signature: "active"))
        notices.dismiss("monitor", signature: "down")
        notices.showAll()
        XCTAssertFalse(notices.hasDismissed)
    }

    func testExistingLegacyManagedAndSelectedCustomInstallations() throws {
        let root = try home()
        let legacy = root.appendingPathComponent("GitHub/snapchat-notify")
        try checkout(legacy)
        assertExisting(inspect(root), legacy)
        let custom = root.appendingPathComponent("custom")
        try checkout(custom)
        XCTAssertEqual(inspect(root, saved: custom), .uncertain)
        try FileManager.default.removeItem(at: legacy)
        assertExisting(inspect(root, saved: custom), custom)
        try FileManager.default.removeItem(at: custom)
        let namedCheckout = root.appendingPathComponent("GitHub/snapchat-notify-app")
        try checkout(namedCheckout)
        assertExisting(inspect(root), namedCheckout)
        try FileManager.default.removeItem(at: namedCheckout)
        let managed = root.appendingPathComponent("Library/Application Support/SnapchatNotify")
        try checkout(managed, managed: true)
        assertExisting(inspect(root), managed)
    }

    func testMissingSavedPathInvalidConfigAndUnknownArtifactsNeverBecomeFresh() throws {
        let root = try home()
        XCTAssertEqual(inspect(root, saved: root.appendingPathComponent("missing")), .uncertain)
        let legacy = root.appendingPathComponent("GitHub/snapchat-notify")
        try checkout(legacy, config: "{")
        guard case .incomplete = inspect(root) else { return XCTFail("Invalid config was not preserved as incomplete") }
        try Data(#"{"targetName":"Example","unknown":true}"#.utf8).write(to: legacy.appendingPathComponent("helper/config.json"))
        guard case .incomplete = inspect(root) else { return XCTFail("Unknown config field was accepted") }
        try Data(#"{"targets":[],"trigger":{"enabled":true}}"#.utf8).write(to: legacy.appendingPathComponent("helper/config.json"))
        guard case .incomplete = inspect(root) else { return XCTFail("Invalid multi-target trigger was accepted") }
        try Data(#"{"targetName":"Example\n"}"#.utf8).write(to: legacy.appendingPathComponent("helper/config.json"))
        guard case .incomplete = inspect(root) else { return XCTFail("Invalid target text was accepted") }
        XCTAssertEqual(try Data(contentsOf: legacy.appendingPathComponent("helper/config.json")),
                       Data(#"{"targetName":"Example\n"}"#.utf8))
        try FileManager.default.removeItem(at: legacy)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("SnapChrome"), withIntermediateDirectories: false)
        XCTAssertEqual(inspect(root), .uncertain)
        try FileManager.default.removeItem(at: root.appendingPathComponent("SnapChrome"))
        let plist = root.appendingPathComponent("Library/LaunchAgents/com.snapchat-notify.watcher.plist")
        try FileManager.default.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: plist)
        XCTAssertEqual(inspect(root), .uncertain)
    }

    func testPartialAndConflictingInstallationsFailClosed() throws {
        let root = try home()
        let legacy = root.appendingPathComponent("GitHub/snapchat-notify")
        try checkout(legacy, config: nil)
        guard case .incomplete = inspect(root) else { return XCTFail("Missing config must be incomplete") }
        let managed = root.appendingPathComponent("Library/Application Support/SnapchatNotify")
        try checkout(managed, managed: true)
        XCTAssertEqual(inspect(root), .uncertain)
        XCTAssertEqual(inspect(root, saved: managed), .uncertain)
        XCTAssertFalse(SetupPresentation(assessment: .uncertain).message.contains("No existing setup"))
    }

    func testSharedBackendConfigVectors() throws {
        let root = try home()
        let legacy = root.appendingPathComponent("GitHub/snapchat-notify")
        try checkout(legacy)
        let config = legacy.appendingPathComponent("helper/config.json")
        let vectors = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("helper/tests/config-vectors.json")
        let items = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: vectors)) as? [[String: Any]])
        for item in items {
            let label = try XCTUnwrap(item["name"] as? String)
            let valid = try XCTUnwrap(item["valid"] as? Bool)
            let data = try JSONSerialization.data(withJSONObject: XCTUnwrap(item["config"]))
            try data.write(to: config)
            switch inspect(root) {
            case .existing where valid, .incomplete where !valid: break
            default: XCTFail("Unexpected classification for \(label)")
            }
            XCTAssertEqual(try Data(contentsOf: config), data, label)
        }
    }

    func testPendingOrInvalidJournalTakesPrecedence() throws {
        let root = try home()
        let source = root.appendingPathComponent("GitHub/snapchat-notify")
        try checkout(source)
        try journal(home: root, state: "pending", source: source)
        XCTAssertEqual(inspect(root, saved: source), .recovery(.migration))
        let file = root.appendingPathComponent("Library/Application Support/SnapchatNotify/migration.json")
        try Data("invalid".utf8).write(to: file)
        XCTAssertEqual(inspect(root, saved: source), .recovery(.needsReview))
        XCTAssertTrue(SetupPresentation(assessment: .recovery(.migration)).title.contains("Recovery"))
    }

    func testCompletedAndRolledBackMigrationKeepTheCorrectSelectedInstallation() throws {
        let root = try home()
        let source = root.appendingPathComponent("GitHub/snapchat-notify")
        let managed = root.appendingPathComponent("Library/Application Support/SnapchatNotify")
        try checkout(source)
        try checkout(managed, managed: true)
        try journal(home: root, state: "complete", source: source)
        assertExisting(inspect(root, saved: source), managed)
        assertExisting(inspect(root, saved: managed, adopted: true), managed)
        assertExisting(inspect(root, saved: source, adopted: true), source)
        try journal(home: root, state: "rolled_back", source: source)
        assertExisting(inspect(root, saved: source), source)
    }

    func testPendingRuntimeUpdateRequiresRecovery() throws {
        let root = try home()
        let managed = root.appendingPathComponent("Library/Application Support/SnapchatNotify")
        try checkout(managed, managed: true)
        let hash = String(repeating: "a", count: 64)
        let hashes = Dictionary(uniqueKeysWithValues: Agent.allCases.map { ($0.rawValue, hash) })
        let modes = Dictionary(uniqueKeysWithValues: Agent.allCases.map { ($0.rawValue, UInt16(0o600)) })
        let value = RuntimeUpdateJournal(version: 1, id: UUID().uuidString, oldRuntimeHash: hash, newRuntimeHash: hash,
            oldAgentHashes: hashes, newAgentHashes: hashes, oldAgentModes: modes, oldOwnershipHash: hash,
            newOwnershipHash: hash, targetSchema: 2, originalSchema: nil, historyHash: nil, state: "pending")
        try JSONEncoder().encode(value).write(to: managed.appendingPathComponent("runtime-update.json"))
        XCTAssertEqual(inspect(root, saved: managed), .recovery(.runtimeUpdate))
        try journal(home: root, state: "pending", source: root.appendingPathComponent("old"))
        XCTAssertEqual(inspect(root, saved: managed), .recovery(.needsReview))
    }
}
