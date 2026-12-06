import XCTest
@testable import RemoteCore

final class ModelTests: XCTestCase {
    func testOtherPlatformsNoticeIsPlainAndPromisesNoDate() {
        let text = otherPlatformsNotice(version: "1.2.0")
        XCTAssertTrue(text.hasPrefix("Windows and Linux: coming later (not available in 1.2.0)."))
        XCTAssertFalse(text.contains("20"), "no dates")
    }

    func testStatusParsesPeopleAndRejectsBadIds() throws {
        let good = #"{"paired":true,"version":"1.0","commands":2,"server":"100.64.0.1:47631","people":[{"id":"0123456789abcdef0123456789abcdef","label":"Friend","enabled":true}]}"#
        let status = try CoreStatus.parse(Data(good.utf8))
        XCTAssertTrue(status.paired)
        XCTAssertEqual(status.commandCount, 2)
        XCTAssertEqual(status.people.map(\.label), ["Friend"])
        let bad = #"{"paired":true,"version":"1.0","people":[{"id":"../x","label":"a","enabled":true}]}"#
        XCTAssertThrowsError(try CoreStatus.parse(Data(bad.utf8)))
        XCTAssertThrowsError(try CoreStatus.parse(Data("nope".utf8)))
    }

    func testCommandListHandlesNullAndRejectsUnknownEventsAndModes() throws {
        XCTAssertEqual(try RemoteCommand.parseList(Data("null".utf8)), [])
        let one = #"[{"id":"abcd1234","label":"Lights","enabled":true,"eventTypes":["chat"],"mode":"shortcut","shortcut":"Flash","timeoutSec":30,"cooldownSec":5}]"#
        let list = try RemoteCommand.parseList(Data(one.utf8))
        XCTAssertEqual(list.first?.detail, "Flash")
        XCTAssertEqual(list.first?.cooldownSec, 5)
        XCTAssertThrowsError(try RemoteCommand.parseList(Data(one.replacingOccurrences(of: "chat", with: "typing").utf8)))
        XCTAssertThrowsError(try RemoteCommand.parseList(Data(one.replacingOccurrences(of: "shortcut\",", with: "magic\",").utf8)))
        let twice = "[" + one.dropFirst().dropLast() + "," + one.dropFirst().dropLast() + "]"
        XCTAssertThrowsError(try RemoteCommand.parseList(Data(twice.utf8)), "duplicate ids are refused")
    }

    func testDraftBuildsArgumentsWithoutAShell() throws {
        let program = CommandDraft(label: " Lights ", events: ["snap", "chat"], kind: .program(path: "/usr/bin/say", arguments: ["hi there", "; rm -rf /"]))
        let args = try program.arguments()
        XCTAssertEqual(Array(args.prefix(6)), ["commands", "add", "--label", "Lights", "--events", "chat,snap"])
        XCTAssertTrue(args.contains("; rm -rf /"), "arguments stay single, untouched items")
        XCTAssertEqual(try CommandDraft(label: "S", events: ["chat"], kind: .shortcut("Flash")).arguments().contains("--shortcut"), true)
    }

    func testDraftRefusesBadInput() {
        func fails(_ draft: CommandDraft) { XCTAssertThrowsError(try draft.arguments()) }
        fails(CommandDraft(label: "", events: ["chat"], kind: .shortcut("x")))
        fails(CommandDraft(label: "a", events: [], kind: .shortcut("x")))
        fails(CommandDraft(label: "a", events: ["typing"], kind: .shortcut("x")))
        fails(CommandDraft(label: "a", events: ["chat"], kind: .program(path: "relative/path", arguments: [])))
        fails(CommandDraft(label: "a", events: ["chat"], kind: .shell("   ")))
        fails(CommandDraft(label: "a", events: ["chat"], kind: .shortcut("x"), target: "not-an-id"))
        fails(CommandDraft(label: "a", events: ["chat"], kind: .shortcut("x"), timeoutSec: 9999))
        fails(CommandDraft(label: "a\nb", events: ["chat"], kind: .shortcut("x")))
    }

    func testInputNormalisation() {
        XCTAssertEqual(Input.serverAddress(" 100.64.0.1 "), "100.64.0.1:47631")
        XCTAssertEqual(Input.serverAddress("my-mac.tail1234.ts.net:50000"), "my-mac.tail1234.ts.net:50000")
        XCTAssertNil(Input.serverAddress("100.64.0.1:80"))
        XCTAssertNil(Input.serverAddress("http://100.64.0.1"))
        XCTAssertNil(Input.serverAddress("a b"))
        XCTAssertEqual(Input.pairingCode("abcd2345"), "ABCD-2345")
        XCTAssertNil(Input.pairingCode("ABCD-234"))
        XCTAssertNil(Input.pairingCode("ABCD-23IO"))
        XCTAssertEqual(Input.fingerprint("AB CD:ef 01 23 45 67"), "abcdef01234567")
        XCTAssertNil(Input.fingerprint("abcd"))
        XCTAssertNil(Input.fingerprint("zzzzzzzzzzzzzz"))
    }

    func testTailscaleAddressRange() {
        XCTAssertTrue(Tailscale.isTailscaleAddress("100.64.0.1"))
        XCTAssertTrue(Tailscale.isTailscaleAddress("100.127.255.254"))
        XCTAssertFalse(Tailscale.isTailscaleAddress("100.128.0.1"))
        XCTAssertFalse(Tailscale.isTailscaleAddress("192.168.1.2"))
        XCTAssertFalse(Tailscale.isTailscaleAddress("100.64.0"))
    }

    func testActivityLogKeepsNewestFirstAndSkipsDamagedLines() {
        let log = """
        {"time":"2026-01-01T10:00:00Z","command":"A","event":"chat","result":"ok"}
        not json
        {"time":"2026-01-01T10:01:00.250Z","command":"B","event":"snap","result":"failed","reason":"timeout"}
        """
        let entries = ActivityEntry.parse(Data(log.utf8))
        XCTAssertEqual(entries.map(\.command), ["B", "A"])
        XCTAssertEqual(entries.first?.reason, "timeout")
    }

    func testListenerStateAndWording() throws {
        let data = Data(#"{"state":"connected","updatedAt":"2026-01-01T10:00:00Z"}"#.utf8)
        let state = try XCTUnwrap(ListenerState.parse(data))
        XCTAssertEqual(ConnectionPresentation.describe(state, agentRunning: true, paired: true).tone, .good)
        XCTAssertEqual(ConnectionPresentation.describe(state, agentRunning: false, paired: true).tone, .idle)
        XCTAssertEqual(ConnectionPresentation.describe(nil, agentRunning: true, paired: false).tone, .idle)
        XCTAssertNil(ListenerState.parse(Data(#"{"state":"Bad State","updatedAt":"2026-01-01T10:00:00Z"}"#.utf8)))
    }

    func testPairingReadsOnlyAddressAndName() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config.json")
        XCTAssertNil(LocalPairing.read(file))
        try Data(#"{"version":1,"server":{"address":"100.64.0.1:47631","nickname":"Desk"},"commands":[]}"#.utf8).write(to: file)
        XCTAssertEqual(LocalPairing.read(file), LocalPairing(server: "100.64.0.1:47631", nickname: "Desk"))
        try Data(#"{"version":1,"commands":[]}"#.utf8).write(to: file)
        XCTAssertNil(LocalPairing.read(file))
    }

    func testShortcutListIsCleanedAndCapped() {
        let text = "Flash\n  Spaced  \n\nbad\u{7}name\n" + (0..<600).map { "S\($0)" }.joined(separator: "\n")
        let names = ShortcutCatalog.parse(Data(text.utf8))
        XCTAssertEqual(names.prefix(2), ["Flash", "Spaced"])
        XCTAssertFalse(names.contains("bad\u{7}name"))
        XCTAssertEqual(names.count, 500)
    }
}
