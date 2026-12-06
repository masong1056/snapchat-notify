import XCTest
@testable import SnapCore

final class RemoteAdminTests: XCTestCase {
    private func json(_ overrides: [String: Any] = [:]) -> Data {
        var root: [String: Any] = [
            "version": 1, "enabled": true, "port": 47631,
            "gateway": ["state": "listening", "address": "100.64.0.1", "port": 47631, "streams": 1],
            "tailscale_address": "100.64.0.1", "fingerprint": "ab12 cd34 ef56",
            "pairing": ["code": "ABCD-2345", "expires_at": "2030-01-01T00:00:00.000Z"],
            "pending": [["id": "0a1b2c3d", "nickname": "Desk", "hostname": "desk-pc", "os": "windows", "client_version": "1.2.0"]],
            "devices": [["id": "11223344", "nickname": "Laptop", "hostname": "lap", "os": "linux", "client_version": "1.2.0",
                         "last_seen": "2030-01-01T00:00:00.000Z"]],
            "targets": [["id": String(repeating: "a", count: 32), "enabled": true, "label": "Lights", "local_name": "Lights"]],
        ]
        for (key, value) in overrides { root[key] = value }
        return try! JSONSerialization.data(withJSONObject: root)
    }

    func testParserAcceptsAValidSnapshot() throws {
        let snapshot = try RemoteSnapshotParser.parse(json())
        XCTAssertTrue(snapshot.enabled)
        XCTAssertEqual(snapshot.pairing?.code, "ABCD-2345")
        XCTAssertEqual(snapshot.pending.map(\.id), ["0a1b2c3d"])
        XCTAssertEqual(snapshot.devices.first?.nickname, "Laptop")
        XCTAssertNotNil(snapshot.devices.first?.lastSeen)
        XCTAssertEqual(snapshot.targets.first?.label, "Lights")
        XCTAssertEqual(RemotePresentation.endpoint(snapshot), "100.64.0.1:47631")
    }

    func testParserAcceptsAnOffSnapshotWithNothingElse() throws {
        let snapshot = try RemoteSnapshotParser.parse(json(["enabled": false, "gateway": NSNull(), "tailscale_address": NSNull(),
            "fingerprint": NSNull(), "pairing": NSNull(), "pending": [], "devices": [], "targets": []]))
        XCTAssertEqual(RemotePresentation.health(snapshot), .off)
        XCTAssertNil(RemotePresentation.endpoint(snapshot) ?? nil)
    }

    func testParserRefusesUnexpectedOrUnsafeContent() {
        let bad: [[String: Any]] = [
            ["version": 2],
            ["port": 80],
            ["pairing": ["code": "abcd-2345", "expires_at": "2030-01-01T00:00:00.000Z"]],
            ["pairing": ["code": "ABCD-2345", "expires_at": "tomorrow"]],
            ["pending": [["id": "XYZ", "nickname": "a", "hostname": "b", "os": "c", "client_version": "d"]]],
            ["devices": [["id": "11223344", "nickname": "bad\u{07}name", "hostname": "b", "os": "c", "client_version": "d"]]],
            ["devices": [["id": "11223344", "nickname": "a", "hostname": "b", "os": "c", "client_version": "d"],
                         ["id": "11223344", "nickname": "a", "hostname": "b", "os": "c", "client_version": "d"]]],
            ["targets": [["id": "short", "enabled": true]]],
            ["gateway": ["state": "Listening!", "streams": 0]],
            ["tailscale_address": "not an address"],
        ]
        for overrides in bad {
            XCTAssertThrowsError(try RemoteSnapshotParser.parse(json(overrides)), "\(overrides)") {
                XCTAssertEqual($0 as? RemoteAdminError, .invalid)
            }
        }
        XCTAssertThrowsError(try RemoteSnapshotParser.parse(Data("nope".utf8)))
        XCTAssertThrowsError(try RemoteSnapshotParser.parse(Data(count: 300_000)))
    }

    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [[String]] = []
        func add(_ value: [String]) { lock.withLock { items.append(value) } }
        var all: [[String]] { lock.withLock { items } }
    }

    func testEnableRollsBackWhenTheAgentWillNotLoad() {
        let calls = Calls()
        let client = RemoteAdminClient { arguments in
            calls.add(arguments)
            if arguments == ["install-agent"] { throw RemoteAdminError.failed }
            return Data()
        }
        XCTAssertThrowsError(try client.enable()) { XCTAssertEqual($0 as? RemoteAdminError, .failed) }
        XCTAssertEqual(calls.all, [["enable"], ["install-agent"], ["disable"]])
    }

    func testEnableDisableAndRestartRunTheRightCommandsInOrder() throws {
        let calls = Calls()
        let client = RemoteAdminClient { calls.add($0); return Data() }
        try client.enable()
        try client.disable()
        try client.restartGateway()
        client.shutDownForRemoval()
        XCTAssertEqual(calls.all, [["enable"], ["install-agent"], ["disable"], ["uninstall-agent"],
                                   ["uninstall-agent"], ["install-agent"], ["disable"], ["uninstall-agent"]])
    }

    func testShutDownForRemovalNeverThrows() {
        let client = RemoteAdminClient { _ in throw RemoteAdminError.unavailable }
        client.shutDownForRemoval()
    }

    func testDeviceCommandsValidateIdsBeforeRunning() throws {
        let calls = Calls()
        let client = RemoteAdminClient { calls.add($0); return Data() }
        for bad in ["", "ABCDEFGH", "0a1b2c3", "0a1b2c3d4", "--all ", "0a1b2c3;"] {
            XCTAssertThrowsError(try client.approve(bad))
            XCTAssertThrowsError(try client.deny(bad))
            XCTAssertThrowsError(try client.forget(bad))
        }
        XCTAssertTrue(calls.all.isEmpty)
        try client.approve("0a1b2c3d")
        try client.deny("0a1b2c3d")
        try client.forget("0a1b2c3d")
        XCTAssertEqual(calls.all, [["approve", "0a1b2c3d"], ["deny", "0a1b2c3d"], ["forget", "0a1b2c3d"]])
    }

    func testLabelsAreValidatedTrimmedAndCanBeCleared() throws {
        let calls = Calls()
        let client = RemoteAdminClient { calls.add($0); return Data() }
        let target = String(repeating: "b", count: 32)
        XCTAssertThrowsError(try client.setLabel(target: "nope", label: "x"))
        XCTAssertThrowsError(try client.setLabel(target: target, label: String(repeating: "x", count: 65)))
        XCTAssertThrowsError(try client.setLabel(target: target, label: "a\nb"))
        XCTAssertTrue(calls.all.isEmpty)
        try client.setLabel(target: target, label: "  Porch light ")
        try client.setLabel(target: target, label: "   ")
        try client.setLabel(target: target, label: nil)
        XCTAssertEqual(calls.all, [["label", target, "Porch light"], ["label", target], ["label", target]])
    }

    func testOnlyKnownHelperMessagesAreRecognised() {
        XCTAssertEqual(RemoteAdminClient.classify(Data("Usage: node helper/cli.js remote x".utf8)), .outdatedRuntime)
        XCTAssertEqual(RemoteAdminClient.classify(Data("A pairing code is already active; wait".utf8)), .busy)
        XCTAssertEqual(RemoteAdminClient.classify(Data("No accessible gui/501 session".utf8)), .noSession)
        XCTAssertEqual(RemoteAdminClient.classify(Data("secret detail".utf8)), .failed)
        XCTAssertFalse((RemoteAdminError.failed.errorDescription ?? "").contains("secret"))
    }

    func testExecuteRunsWithoutAShellCapsOutputAndTimesOut() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("remote-admin-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let script = directory.appendingPathComponent("fake.sh")
        try Data("case \"$2\" in\nok) echo '{\"a\":1}';;\nbig) head -c 2000000 /dev/zero;;\nslow) sleep 5;;\nfail) echo 'secret detail' >&2; exit 3;;\nesac\n".utf8)
            .write(to: script)
        func run(_ word: String, timeout: TimeInterval = 10) throws -> Data {
            try RemoteAdminClient.execute(node: "/bin/sh", cli: script.path, arguments: [word], environment: ["PATH": "/usr/bin:/bin"], timeout: timeout)
        }
        XCTAssertEqual(String(decoding: try run("ok"), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines), "{\"a\":1}")
        XCTAssertThrowsError(try run("big")) { XCTAssertEqual($0 as? RemoteAdminError, .invalid) }
        XCTAssertThrowsError(try run("slow", timeout: 0.3)) { XCTAssertEqual($0 as? RemoteAdminError, .timeout) }
        XCTAssertThrowsError(try run("fail")) { XCTAssertEqual($0 as? RemoteAdminError, .failed) }
    }

    func testPresentationWording() throws {
        let running = try RemoteSnapshotParser.parse(json())
        XCTAssertEqual(RemotePresentation.health(running), .running)
        XCTAssertTrue(RemotePresentation.statusText(running).contains("1 device is connected"))
        for (state, health) in [("waiting-for-tailscale", RemotePresentation.Health.waitingForTailscale), ("disabled", .starting),
                                ("stopped", .starting), ("error", .problem)] {
            let snapshot = try RemoteSnapshotParser.parse(json(["gateway": ["state": state, "streams": 0]]))
            XCTAssertEqual(RemotePresentation.health(snapshot), health, state)
        }
        let waiting = try RemoteSnapshotParser.parse(json(["gateway": NSNull()]))
        XCTAssertEqual(RemotePresentation.health(waiting), .starting)

        let pairing = RemoteSnapshot.Pairing(code: "ABCD-2345", expiresAt: Date(timeIntervalSince1970: 1000))
        XCTAssertEqual(RemotePresentation.secondsLeft(pairing, now: Date(timeIntervalSince1970: 940.2)), 60)
        XCTAssertEqual(RemotePresentation.secondsLeft(pairing, now: Date(timeIntervalSince1970: 2000)), 0)
        XCTAssertEqual(RemotePresentation.countdown(65), "1:05")
        XCTAssertEqual(RemotePresentation.lastSeen(nil), "Not connected yet")
        XCTAssertEqual(RemotePresentation.lastSeen(Date(), now: Date()), "Connected just now")
    }
}
