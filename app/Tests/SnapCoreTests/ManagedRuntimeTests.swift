import XCTest
import CryptoKit
@testable import SnapCore

final class ManagedRuntimeTests: XCTestCase {
    func testCopiesVerifiedRuntimeAndRejectsTampering() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("snap-runtime-\(UUID().uuidString)")
        let source = root.appendingPathComponent("source")
        let destination = root.appendingPathComponent("destination")
        try FileManager.default.createDirectory(at: source.appendingPathComponent("helper"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var files: [String: String] = [:]
        for name in ["node", "NODE-LICENSE", "node-version.json", "helper/cli.js"] {
            let data = Data(name.utf8)
            try data.write(to: source.appendingPathComponent(name))
            files[name] = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
        let manifest: [String: Any] = ["version": 1, "nodeVersion": "v24.22.3",
                                       "bundle": String(repeating: "a", count: 64), "files": files]
        try JSONSerialization.data(withJSONObject: manifest).write(to: source.appendingPathComponent("manifest.json"))
        let runtime = ManagedRuntime()
        try runtime.install(from: source, to: destination)
        XCTAssertEqual(try runtime.verify(at: destination).nodeVersion, "v24.22.3")
        XCTAssertThrowsError(try runtime.install(from: source, to: destination))
        try Data("tampered".utf8).write(to: destination.appendingPathComponent("helper/cli.js"))
        XCTAssertThrowsError(try runtime.verify(at: destination))
    }

    func testRejectsManifestPathTraversal() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("snap-runtime-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let hash = String(repeating: "a", count: 64)
        let files = ["node": hash, "NODE-LICENSE": hash, "node-version.json": hash, "helper/cli.js": hash, "helper/../secrets.js": hash]
        try JSONSerialization.data(withJSONObject: ["version": 1, "nodeVersion": "v24", "bundle": hash, "files": files])
            .write(to: root.appendingPathComponent("manifest.json"))
        XCTAssertThrowsError(try ManagedRuntime().verify(at: root))
    }
}
