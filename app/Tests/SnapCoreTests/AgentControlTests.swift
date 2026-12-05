import XCTest
import CryptoKit
@testable import SnapCore

private final class FakeAgentClient: AgentClient {
    var present: Set<Agent> = [.chrome, .watcher]
    var active: Set<Agent> = []
    var calls: [String] = []
    var fail: String?
    func installed(_ agent: Agent) throws -> Bool { present.contains(agent) }
    func loaded(_ agent: Agent) throws -> Bool { active.contains(agent) }
    func bootstrap(_ agent: Agent) throws {
        calls.append("start:\(agent.rawValue)")
        if fail == "start" { throw ControlError.failed("fail") }
        active.insert(agent)
    }
    func bootout(_ agent: Agent) throws { calls.append("stop:\(agent.rawValue)"); active.remove(agent) }
    func kickstart(_ agent: Agent) throws { calls.append("restart:\(agent.rawValue)") }
}

private final class FakeRunner: CommandRunning {
    var calls: [[String]] = []
    var output = "path = /unknown"
    func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) throws -> Int32 {
        calls.append([executable] + arguments)
        return 0
    }
    func capture(_ executable: String, _ arguments: [String], timeout: TimeInterval) throws -> (Int32, String) {
        calls.append([executable] + arguments)
        return (0, output)
    }
}

final class AgentControlTests: XCTestCase {
    func testStartStopRestartAreOrderedAndIdempotent() throws {
        let client = FakeAgentClient()
        var verified = 0
        let control = AgentController(client: client, verifyWatcher: { verified += 1 })
        try control.start()
        try control.start()
        XCTAssertEqual(client.calls, ["start:\(Agent.chrome.rawValue)", "start:\(Agent.watcher.rawValue)"])
        XCTAssertEqual(verified, 1)
        client.calls = []
        try control.restart()
        XCTAssertEqual(client.calls, ["restart:\(Agent.chrome.rawValue)", "restart:\(Agent.watcher.rawValue)"])
        XCTAssertEqual(verified, 2)
        client.calls = []
        try control.stop()
        try control.stop()
        XCTAssertEqual(client.calls, ["stop:\(Agent.watcher.rawValue)", "stop:\(Agent.chrome.rawValue)"])
        XCTAssertThrowsError(try control.restart())
    }

    func testMissingAndFailingAgentsFailClosed() throws {
        let client = FakeAgentClient()
        client.present.remove(.watcher)
        let control = AgentController(client: client, verifyWatcher: {})
        XCTAssertThrowsError(try control.start())
        XCTAssertTrue(client.calls.isEmpty)
        client.present.insert(.watcher)
        client.fail = "start"
        XCTAssertThrowsError(try control.start())
        XCTAssertEqual(client.calls.count, 1)
    }

    func testLaunchctlUsesOwnedFilesAndExpectedArguments() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("snap-agents-\(UUID().uuidString)")
        let home = root.appendingPathComponent("home")
        let checkout = root.appendingPathComponent("repo")
        let dir = home.appendingPathComponent("Library/LaunchAgents")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: checkout.appendingPathComponent("helper/data"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var entries: [[String: String]] = []
        for agent in Agent.allCases {
            let file = dir.appendingPathComponent("\(agent.rawValue).plist")
            let plist: [String: Any] = ["Label": agent.rawValue, "ProgramArguments": [
                "/usr/bin/true", checkout.appendingPathComponent("helper/agent-runner.js").path,
                "/unused", "capture", "/usr/bin/true", checkout.appendingPathComponent("helper/cli.js").path, "watch"
            ]]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: file)
            let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            entries.append(["label": agent.rawValue, "file": file.path, "hash": hash])
        }
        try JSONSerialization.data(withJSONObject: ["version": 1, "items": entries])
            .write(to: checkout.appendingPathComponent("helper/data/agents.json"))
        let runner = FakeRunner()
        let client = LaunchctlClient(checkout: checkout, home: home, uid: 501, runner: runner)
        XCTAssertEqual(try client.nodePath(), "/usr/bin/true")
        try client.bootstrap(.watcher)
        try client.kickstart(.watcher)
        try client.bootout(.chrome)
        XCTAssertEqual(runner.calls, [
            ["/bin/launchctl", "bootstrap", "gui/501", dir.appendingPathComponent("\(Agent.watcher.rawValue).plist").path],
            ["/bin/launchctl", "kickstart", "-k", "gui/501/\(Agent.watcher.rawValue)"],
            ["/bin/launchctl", "bootout", "gui/501/\(Agent.chrome.rawValue)"]
        ])
        runner.output = "path = \(dir.appendingPathComponent("\(Agent.watcher.rawValue).plist").path)\n"
        XCTAssertTrue(try client.loaded(.watcher))
        runner.output = "path = /somebody-else.plist\n"
        XCTAssertThrowsError(try client.loaded(.watcher)) { error in
            XCTAssertEqual((error as? ControlError)?.diagnosticCode, "loaded_path_mismatch")
        }
        let manifestPath = checkout.appendingPathComponent("helper/data/agents.json")
        let originalManifest = try Data(contentsOf: manifestPath)
        try FileManager.default.removeItem(at: manifestPath)
        XCTAssertThrowsError(try client.nodePath()) { error in
            XCTAssertTrue(error.localizedDescription.contains("manifest is missing"))
            XCTAssertEqual((error as? ControlError)?.diagnosticCode, "manifest_missing")
        }
        try originalManifest.write(to: manifestPath)
        let link = root.appendingPathComponent("node-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: "/usr/bin/true"))
        let watcherFile = dir.appendingPathComponent("\(Agent.watcher.rawValue).plist")
        let data = try Data(contentsOf: watcherFile)
        var watcher = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        var arguments = try XCTUnwrap(watcher["ProgramArguments"] as? [String])
        arguments[0] = link.path
        arguments[4] = link.path
        watcher["ProgramArguments"] = arguments
        let linkedPlist = try PropertyListSerialization.data(fromPropertyList: watcher, format: .xml, options: 0)
        try linkedPlist.write(to: watcherFile)
        entries[1]["hash"] = SHA256.hash(data: linkedPlist).map { String(format: "%02x", $0) }.joined()
        try JSONSerialization.data(withJSONObject: ["version": 1, "items": entries]).write(to: manifestPath)
        XCTAssertEqual(try client.nodePath(), link.path)
        let count = runner.calls.count
        try Data("tampered".utf8).write(to: watcherFile)
        XCTAssertThrowsError(try client.kickstart(.watcher)) { error in
            XCTAssertEqual((error as? ControlError)?.diagnosticCode, "plist_hash_mismatch")
        }
        XCTAssertEqual(runner.calls.count, count)
    }
}
