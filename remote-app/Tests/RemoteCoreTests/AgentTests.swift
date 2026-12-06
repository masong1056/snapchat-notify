import XCTest
@testable import RemoteCore

private final class FakeControl: LaunchControl, @unchecked Sendable {
    var loaded = false
    var calls: [String] = []
    func isLoaded(label: String) throws -> Bool { loaded }
    func bootstrap(plist: URL) throws { calls.append("bootstrap"); loaded = true }
    func bootout(label: String) throws { calls.append("bootout"); loaded = false }
}

final class AgentTests: XCTestCase {
    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: home) }

    private func agent(_ path: String, _ control: FakeControl) -> ListenerAgent {
        ListenerAgent(binary: URL(fileURLWithPath: path), paths: RemotePaths(home: home), control: control)
    }

    func testInstallWritesOurPlistAndLoadsIt() throws {
        let control = FakeControl()
        let agent = agent("/Applications/R.app/Contents/Helpers/snapchat-notify-remote", control)
        XCTAssertEqual(agent.installation(), .missing)
        try agent.install()
        XCTAssertEqual(agent.installation(), .current)
        XCTAssertEqual(control.calls, ["bootstrap"])
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: agent.paths.agentPlist), format: nil) as? [String: Any])
        XCTAssertEqual(plist["Label"] as? String, ListenerAgent.label)
        let arguments = try XCTUnwrap(plist["ProgramArguments"] as? [String])
        XCTAssertEqual(arguments.suffix(2), ["listen", "--json"])
        XCTAssertFalse(arguments.contains("sh"), "no shell is involved")
        let mode = try FileManager.default.attributesOfItem(atPath: agent.paths.support.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o700)
    }

    func testStalePathIsRepairedAfterTheAppMoves() throws {
        let control = FakeControl()
        try agent("/Applications/R.app/Contents/Helpers/snapchat-notify-remote", control).install()
        let moved = agent("/Users/x/Downloads/R.app/Contents/Helpers/snapchat-notify-remote", control)
        XCTAssertEqual(moved.installation(), .stale)
        try moved.repairIfStale()
        XCTAssertEqual(moved.installation(), .current)
        XCTAssertEqual(control.calls, ["bootstrap", "bootout", "bootstrap"])
    }

    func testRepairDoesNothingWhenTheUserTurnedListeningOff() throws {
        let control = FakeControl()
        try agent("/A/R.app/Contents/Helpers/snapchat-notify-remote", control).repairIfStale()
        XCTAssertTrue(control.calls.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: RemotePaths(home: home).agentPlist.path))
    }

    func testForeignFileIsNeverOverwrittenOrRemoved() throws {
        let control = FakeControl()
        let agent = agent("/A/R.app/Contents/Helpers/snapchat-notify-remote", control)
        try FileManager.default.createDirectory(at: agent.paths.launchAgents, withIntermediateDirectories: true)
        let foreign = Data(#"<?xml version="1.0"?><plist version="1.0"><dict><key>Label</key><string>other</string></dict></plist>"#.utf8)
        try foreign.write(to: agent.paths.agentPlist)
        XCTAssertEqual(agent.installation(), .foreign)
        XCTAssertThrowsError(try agent.install())
        XCTAssertThrowsError(try agent.uninstall())
        try agent.repairIfStale()
        XCTAssertEqual(try Data(contentsOf: agent.paths.agentPlist), foreign)
        XCTAssertTrue(control.calls.isEmpty)
    }

    func testUninstallStopsThenRemoves() throws {
        let control = FakeControl()
        let agent = agent("/A/R.app/Contents/Helpers/snapchat-notify-remote", control)
        try agent.install()
        try agent.uninstall()
        XCTAssertEqual(agent.installation(), .missing)
        XCTAssertEqual(control.calls, ["bootstrap", "bootout"])
    }
}

/// Talks to the real launchd. Off unless SNR_LIVE_LAUNCHD=1, because it starts and stops a real background item
/// (from a temporary folder, with a harmless program).
final class LiveLaunchdTests: XCTestCase {
    func testRealInstallStartsAndUninstallStops() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SNR_LIVE_LAUNCHD"] == "1")
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let bin = home.appendingPathComponent("Helpers"); try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let fake = bin.appendingPathComponent("snapchat-notify-remote")
        try Data("#!/bin/sh\nsleep 60\n".utf8).write(to: fake)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        let agent = ListenerAgent(binary: fake, paths: RemotePaths(home: home))
        XCTAssertFalse(agent.isRunning(), "a real background item with this name is already loaded; stop it first")
        try agent.install()
        XCTAssertTrue(agent.isRunning())
        XCTAssertEqual(agent.installation(), .current)
        try agent.uninstall()
        XCTAssertFalse(agent.isRunning())
        XCTAssertEqual(agent.installation(), .missing)
    }
}

final class CoreClientTests: XCTestCase {
    private func client(status: Int32 = 0, out: String = "", err: String = "") -> CoreClient {
        CoreClient { _, _ in ProcessOutput(status: status, stdout: Data(out.utf8), stderr: Data(err.utf8), truncated: false) }
    }

    func testOnlyTheCoresErrorSentenceIsShown() async {
        let noisy = client(status: 1, err: "debug stuff secret\nError: Wrong code.\u{1b}[31m trailing\n")
        do { _ = try await noisy.status(); XCTFail("should fail") } catch { XCTAssertEqual(error as? RemoteError, .message("Wrong code.[31m trailing")) }
        let silent = client(status: 1, err: "panic: something with /Users/x/secret")
        do { _ = try await silent.status(); XCTFail() } catch {
            XCTAssertFalse((error as? RemoteError)?.errorDescription?.contains("/Users") ?? true)
        }
    }

    func testDiscoverChecksAddressAndAnswerShape() async throws {
        let ok = client(out: "Server fingerprint: ab12 cd34 ef56\n")
        let found = try await ok.discover(address: "100.64.0.1")
        XCTAssertEqual(found, "ab12 cd34 ef56")
        do { _ = try await client(out: "hello").discover(address: "100.64.0.1"); XCTFail() } catch { XCTAssertEqual(error as? RemoteError, .invalid) }
        do { _ = try await ok.discover(address: "bad host"); XCTFail() } catch { XCTAssertNotNil(error as? RemoteError) }
    }

    func testPairBuildsArgumentsAndValidatesFirst() async throws {
        let seen = Seen()
        let core = CoreClient { arguments, timeout in
            await seen.set(arguments, timeout)
            return ProcessOutput(status: 0, stdout: Data(), stderr: Data(), truncated: false)
        }
        try await core.pair(address: "100.64.0.1", code: "abcd2345", fingerprint: "AB CD EF 01 23 45", nickname: "  Desk ")
        let (arguments, timeout) = await seen.value
        XCTAssertEqual(arguments, ["pair", "--server", "100.64.0.1:47631", "--code", "ABCD-2345", "--fingerprint", "abcdef012345", "--name", "Desk"])
        XCTAssertGreaterThan(timeout, 360)
        do { try await core.pair(address: "100.64.0.1", code: "short", fingerprint: "abcdef012345", nickname: ""); XCTFail() } catch {}
    }

    func testCommandIdsAreChecked() async {
        for bad in ["", "../etc", "ABCDEF12", "abcd123"] {
            do { try await client().remove(bad); XCTFail(bad) } catch { XCTAssertEqual(error as? RemoteError, .invalid) }
        }
        do { try await client().remove("abcd1234") } catch { XCTFail("valid id refused") }
    }

    func testMissingProgramIsReported() async {
        let core = CoreClient(binary: URL(fileURLWithPath: "/nonexistent/snapchat-notify-remote"), directory: FileManager.default.temporaryDirectory)
        do { _ = try await core.status(); XCTFail() } catch { XCTAssertEqual(error as? RemoteError, .coreMissing) }
    }

    func testProcessRunnerCapsAndTimesOut() async throws {
        let ok = try await ProcessRunner.run(executable: "/bin/echo", arguments: ["hi"], environment: [:], timeout: 5)
        XCTAssertEqual(String(decoding: ok.stdout, as: UTF8.self), "hi\n")
        do {
            _ = try await ProcessRunner.run(executable: "/bin/sleep", arguments: ["5"], environment: [:], timeout: 0.3)
            XCTFail("should time out")
        } catch { XCTAssertEqual(error as? RemoteError, .timeout) }
        let big = try await ProcessRunner.run(executable: "/usr/bin/head", arguments: ["-c", "5000", "/dev/zero"], environment: [:], timeout: 5, stdoutLimit: 1000)
        XCTAssertTrue(big.truncated)
        XCTAssertLessThanOrEqual(big.stdout.count, 1000)
    }
}

private actor Seen {
    var value: ([String], TimeInterval) = ([], 0)
    func set(_ a: [String], _ t: TimeInterval) { value = (a, t) }
}
