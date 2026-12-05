import XCTest
import CryptoKit
import CSQLite
@testable import SnapCore

final class ContactsTests: XCTestCase {
    func testDiscoveryIndicatorExpiresAndRejectsMalformedState() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("snap-discovery-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("contacts-discovery.json")
        let time = Date(timeIntervalSince1970: 1)
        XCTAssertFalse(try DiscoveryStatus.read(dataDirectory: directory, now: time).active)
        try Data(#"{"version":1,"started":1000,"expires":601000}"#.utf8).write(to: file)
        XCTAssertTrue(try DiscoveryStatus.read(dataDirectory: directory, now: time).active)
        XCTAssertFalse(try DiscoveryStatus.read(dataDirectory: directory, now: Date(timeIntervalSince1970: 601)).active)
        try Data(#"{"version":true,"started":1000,"expires":601000}"#.utf8).write(to: file)
        XCTAssertFalse(try DiscoveryStatus.read(dataDirectory: directory, now: time).active)
        try Data(#"{"version":1,"started":0,"expires":9223372036854775807}"#.utf8).write(to: file)
        XCTAssertFalse(try DiscoveryStatus.read(dataDirectory: directory, now: time).active)
    }

    func testNameSelectionUsesHiddenTargetApplyAndRollback() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("snap-names-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("helper/data"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SettingsStore(checkout: root)
        try Data(#"{"targetUuid":"11111111-1111-4111-8111-111111111111"}"#.utf8).write(to: store.config)
        let doc = try store.load()
        var draft = doc.initial
        draft.targetHandle = "abcdef0123456789abcd"
        draft.targetLabel = "Friend"
        XCTAssertNoThrow(try doc.validate(draft))
        XCTAssertFalse(String(describing: doc.changes(draft)).contains("22222222"))
        var pinned = false
        try store.applySelection(document: doc, draft: draft,
            resolve: { handle, name in
                XCTAssertEqual(handle, draft.targetHandle)
                XCTAssertEqual(name, "Friend")
                return "22222222-2222-4222-8222-222222222222"
            }, pin: { _ in pinned = true }, validateBackend: { _ in true }, restart: {})
        XCTAssertTrue(pinned)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: store.config)) as? [String: Any])
        XCTAssertEqual(object["targetUuid"] as? String, "22222222-2222-4222-8222-222222222222")
        XCTAssertEqual(object["confirmedTargetUuid"] as? String, object["targetUuid"] as? String)
        let second = try store.load()
        var next = second.initial
        next.targetHandle = draft.targetHandle
        next.targetLabel = draft.targetLabel
        var restartCount = 0
        pinned = false
        XCTAssertThrowsError(try store.applySelection(document: second, draft: next,
            resolve: { _,_ in "33333333-3333-4333-8333-333333333333" }, pin: { _ in pinned = true },
            validateBackend: { _ in true }, restart: {
                restartCount += 1
                if restartCount == 1 { throw ControlError.failed("simulated failure") }
            }))
        XCTAssertEqual(try Data(contentsOf: store.config), second.original)
        XCTAssertEqual(restartCount, 2)
        XCTAssertFalse(pinned)
    }

    func testContactHandleResolveNeverReturnsAChangedOrMissingName() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("snap-names-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("helper/data"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("helper/data/contacts.sqlite")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(file.path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, """
            CREATE TABLE contacts(handle TEXT, candidate TEXT, nickname TEXT);
            CREATE TABLE observations(handle TEXT, name TEXT, last_seen TEXT);
            INSERT INTO contacts VALUES('abcdef0123456789abcd','22222222-2222-4222-8222-222222222222','Friend');
            """, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
        let client = ContactsClient(checkout: root)
        XCTAssertEqual(try client.resolveForSettings(handle: "abcdef0123456789abcd", expectedName: "Friend"),
                       "22222222-2222-4222-8222-222222222222")
        XCTAssertThrowsError(try client.resolveForSettings(handle: "abcdef0123456789abcd", expectedName: "Old name"))
        XCTAssertThrowsError(try client.resolveForSettings(handle: "invalid", expectedName: "Friend"))
    }

    func testContactsClientUsesPrivateInputAndSupportsDiscoveryControls() throws {
        let paths = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":")
        guard let node = paths.map({ "\($0)/node" }).first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw XCTSkip("Node is unavailable")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("snap-contacts-cli-\(UUID().uuidString)")
        let checkout = root.appendingPathComponent("checkout")
        let home = root.appendingPathComponent("home")
        let helper = checkout.appendingPathComponent("helper")
        let agents = home.appendingPathComponent("Library/LaunchAgents")
        try FileManager.default.createDirectory(at: helper.appendingPathComponent("data"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("helper")
        for file in try FileManager.default.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)
            where file.pathExtension == "js" {
            try FileManager.default.copyItem(at: file, to: helper.appendingPathComponent(file.lastPathComponent))
        }
        try Data(#"{"targetUuid":"11111111-1111-4111-8111-111111111111"}"#.utf8)
            .write(to: helper.appendingPathComponent("config.json"))
        let plist = agents.appendingPathComponent("\(Agent.watcher.rawValue).plist")
        let definition: [String: Any] = ["Label": Agent.watcher.rawValue, "ProgramArguments": [
            node, helper.appendingPathComponent("agent-runner.js").path, helper.appendingPathComponent("data/log").path,
            "capture", node, helper.appendingPathComponent("cli.js").path, "watch"]]
        let data = try PropertyListSerialization.data(fromPropertyList: definition, format: .xml, options: 0)
        try data.write(to: plist)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        try JSONSerialization.data(withJSONObject: ["version": 1, "items": [
            ["label": Agent.watcher.rawValue, "file": plist.path, "hash": digest]
        ]]).write(to: helper.appendingPathComponent("data/agents.json"))
        let client = ContactsClient(checkout: checkout, home: home)
        XCTAssertFalse(try client.list().discovery.active)
        try client.nicknameCurrent("Favorite")
        let contact = try XCTUnwrap(client.list().contacts.first)
        XCTAssertEqual(contact.displayName, "Favorite")
        XCTAssertTrue(contact.selected)
        let diagnostic = try client.discoveryDiagnostic()
        XCTAssertFalse(diagnostic.contains("Favorite"))
        XCTAssertFalse(diagnostic.contains("11111111"))
        XCTAssertTrue(diagnostic.contains("current_target"))
        try client.start(minutes: 10)
        XCTAssertTrue(try client.list().discovery.active)
        try FileManager.default.removeItem(at: plist)
        XCTAssertThrowsError(try client.stopAndVerifyDiscovery())
        XCTAssertTrue(try DiscoveryStatus.read(dataDirectory: helper.appendingPathComponent("data")).active)
        try data.write(to: plist)
        try client.stopAndVerifyDiscovery()
        XCTAssertFalse(try client.list().discovery.active)
        try client.stopAndVerifyDiscovery()
        XCTAssertFalse(FileManager.default.fileExists(atPath: helper.appendingPathComponent("data/contacts-discovery.json").path))
        try client.rename(handle: contact.handle, name: "Renamed")
        XCTAssertEqual(try client.list().contacts.first?.displayName, "Renamed")
        try client.forget(handle: contact.handle)
        XCTAssertTrue(try client.list().contacts.isEmpty)
    }
}
