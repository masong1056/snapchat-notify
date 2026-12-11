import XCTest
@testable import SnapCore

final class BrowserRecoveryTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("snap-recovery-\(UUID().uuidString)")
        let profile = root.appendingPathComponent("chrome-profile")
        for path in ["Default/Service Worker", "Default/GPUCache", "Default/Code Cache", "Default/Network",
                     "Default/Local Storage", "GrShaderCache", "ShaderCache"] {
            let directory = profile.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(path.utf8).write(to: directory.appendingPathComponent("file"))
        }
        try Data("cookie".utf8).write(to: profile.appendingPathComponent("Default/Network/Cookies"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testMovesOnlyCacheFoldersIntoABackupAndKeepsSignIn() throws {
        let moved = try BrowserCacheBackup.move(root: root, now: Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(moved, 5)
        let profile = root.appendingPathComponent("chrome-profile")
        for name in ["Default/Service Worker", "Default/GPUCache", "Default/Code Cache", "GrShaderCache", "ShaderCache"] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: profile.appendingPathComponent(name).path), name)
        }
        for name in ["Default/Network/Cookies", "Default/Local Storage/file"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: profile.appendingPathComponent(name).path), name)
        }
        let backup = root.appendingPathComponent("cache-backups/20231114T221320Z")
        XCTAssertEqual(try String(contentsOf: backup.appendingPathComponent("Default/Service Worker/file"), encoding: .utf8), "Default/Service Worker")
        XCTAssertTrue(FileManager.default.fileExists(atPath: backup.appendingPathComponent("profile/ShaderCache/file").path))
    }

    func testMissingProfileAndSymlinkedCacheAreLeftAlone() throws {
        let elsewhere = FileManager.default.temporaryDirectory.appendingPathComponent("snap-elsewhere-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: elsewhere) }
        let link = root.appendingPathComponent("chrome-profile/Default/GPUCache")
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: elsewhere)
        XCTAssertEqual(try BrowserCacheBackup.move(root: root), 4)
        XCTAssertTrue(FileManager.default.fileExists(atPath: elsewhere.path))
        XCTAssertThrowsError(try BrowserCacheBackup.move(root: root.appendingPathComponent("missing")))
    }

    private func writeState(status: String, code: String, at: Date, extra: String = "") throws -> URL {
        let json = "{\"version\":1,\"status\":\"\(status)\",\"code\":\"\(code)\",\"at\":\(Int(at.timeIntervalSince1970 * 1000)),\"moved\":3,\"attempts\":[1]\(extra)}"
        try Data(json.utf8).write(to: root.appendingPathComponent("browser-recovery.json"))
        return root
    }

    func testRecoveredAndFailedNoticesUseTheErrorFiveWording() throws {
        let now = Date()
        let recovered = BrowserRecoveryNotice.read(dataDirectory: try writeState(status: "recovered", code: "ok", at: now), now: now)
        XCTAssertEqual(recovered?.kind, .recovered)
        XCTAssertTrue(recovered?.message.hasPrefix("Snapchat tab crashed (Error 5) - recovered") ?? false)
        let failed = BrowserRecoveryNotice.read(dataDirectory: try writeState(status: "failed", code: "start-failed", at: now), now: now)
        XCTAssertEqual(failed?.kind, .failed)
        XCTAssertTrue(failed?.message.contains("did not complete") ?? false)
        let paused = BrowserRecoveryNotice.read(dataDirectory: try writeState(status: "failed", code: "rate-limited", at: now), now: now)
        XCTAssertTrue(paused?.message.contains("keeps crashing") ?? false)
    }

    func testOldInvalidAndUnexpectedStateIsIgnored() throws {
        let now = Date()
        XCTAssertNil(BrowserRecoveryNotice.read(dataDirectory: root, now: now))
        XCTAssertNil(BrowserRecoveryNotice.read(dataDirectory: try writeState(status: "recovered", code: "ok",
            at: now.addingTimeInterval(-8 * 24 * 3600)), now: now))
        XCTAssertNil(BrowserRecoveryNotice.read(dataDirectory: try writeState(status: "recovered", code: "ok",
            at: now.addingTimeInterval(3600)), now: now))
        XCTAssertNil(BrowserRecoveryNotice.read(dataDirectory: try writeState(status: "recovered", code: "ok", at: now,
            extra: ",\"path\":\"/Users/x\""), now: now))
        XCTAssertNil(BrowserRecoveryNotice.read(dataDirectory: try writeState(status: "oops", code: "ok", at: now), now: now))
    }
}
