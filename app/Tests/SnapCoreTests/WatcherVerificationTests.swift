import XCTest
@testable import SnapCore

final class WatcherVerificationTests: XCTestCase {
    func testRestartRequiresNewLivePIDAndNewHeartbeat() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("snap-watch-\(UUID().uuidString)")
        let data = root.appendingPathComponent("helper/data")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func write(_ pid: Int, _ date: Date) throws {
            try JSONSerialization.data(withJSONObject: ["pid": pid]).write(to: data.appendingPathComponent("watch.lock"))
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            try JSONSerialization.data(withJSONObject: ["updated_at": formatter.string(from: date)])
                .write(to: data.appendingPathComponent("monitor-state.json"))
        }
        let now = Date()
        try write(123, now.addingTimeInterval(-5))
        let previous = WatcherSnapshot(checkout: root)
        try write(456, now)
        XCTAssertNoThrow(try WatcherSnapshot.waitForRestart(checkout: root, previous: previous,
            started: now, timeout: 0, pidCheck: { _ in .available }))
        XCTAssertThrowsError(try WatcherSnapshot.waitForRestart(checkout: root, previous: previous,
            started: now, timeout: 0, pidCheck: { _ in .unavailable }))
        try write(123, now)
        XCTAssertThrowsError(try WatcherSnapshot.waitForRestart(checkout: root, previous: previous,
            started: now, timeout: 0, pidCheck: { _ in .available }))
    }
}
