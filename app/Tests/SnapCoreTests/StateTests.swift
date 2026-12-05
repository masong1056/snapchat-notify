import XCTest
@testable import SnapCore

final class StateTests: XCTestCase {
    private let now = parseDate("2026-11-29T08:00:00.000Z")!
    private let healthyAgents = AgentStates(chrome: .available, watcher: .available)

    private func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("snap-state-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("helper/data"), withIntermediateDirectories: true)
        try Data(#"{"targetUuid":"08a90cb8-21a9-5c6a-ac01-951f7277f002"}"#.utf8)
            .write(to: root.appendingPathComponent("helper/config.json"))
        try Data(#"{"pid":1234,"token":"not displayed"}"#.utf8).write(to: root.appendingPathComponent("helper/data/watch.lock"))
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func writeState(_ root: URL, state: String = "healthy", reason: String = "none",
                            updated: String = "2026-11-29T08:00:00.000Z", gap: String? = nil,
                            lastGap: Int? = nil) throws {
        let content: [String: Any] = [
            "version": 1, "state": state, "reason": reason, "updated_at": updated,
            "last_healthy_at": "2026-11-29T07:59:55.000Z",
            "gap_started_at": gap as Any? ?? NSNull(), "last_gap_duration_ms": lastGap as Any? ?? NSNull(),
            "down_reported": false, "last_alert": ["down": 0, "recovered": 0]
        ]
        try JSONSerialization.data(withJSONObject: content).write(to: root.appendingPathComponent("helper/data/monitor-state.json"))
    }

    private func read(_ root: URL, agents: AgentStates? = nil, endpoint: Availability = .available,
                      running: Availability = .available) -> Status {
        StateReader().read(checkout: root, agents: agents ?? healthyAgents, endpoint: endpoint, now: now, pidCheck: { _ in running })
    }

    func testHealthyStillMarksDeliveryAndPageAsUnverified() throws {
        let root = try fixture()
        try writeState(root)
        let status = read(root)
        XCTAssertEqual(status.overall.level, .healthy)
        XCTAssertEqual(status.page.level, .unverified)
        XCTAssertEqual(status.recovery.level, .unverified)
        XCTAssertEqual(status.watcher.level, .unverified)
        XCTAssertEqual(status.chrome.label, "Reachable")
        XCTAssertEqual(status.watcher.label, "Running (heartbeat recent)")
        XCTAssertEqual(status.page.label, "Attached (reported by watcher)")
        XCTAssertEqual(status.recovery.label, "Agents loaded")
        XCTAssertEqual(status.targetConfigured, true)
        XCTAssertNil(status.gapDuration)
        XCTAssertFalse(String(describing: status).contains("08a90cb8"))
    }

    func testGapDownAndRecovery() throws {
        let root = try fixture()
        try writeState(root, state: "degraded", reason: "page-missing", gap: "2026-11-29T07:59:30.000Z")
        var status = read(root)
        XCTAssertEqual(status.overall.level, .degraded)
        XCTAssertEqual(status.page.level, .down)
        XCTAssertEqual(status.gapDuration, 30)
        try writeState(root, state: "down", reason: "debug-port-unreachable", gap: "2026-11-29T07:57:30.000Z")
        status = read(root)
        XCTAssertEqual(status.overall.level, .down)
        try writeState(root, lastGap: 150_000)
        status = read(root)
        XCTAssertNil(status.gapDuration)
        XCTAssertEqual(status.lastGapDuration, 150)
    }

    func testCountsOnlyEnabledConfiguredPeople() throws {
        let root = try fixture()
        try writeState(root)
        try Data(#"{"targets":[{"uuid":"11111111-1111-4111-8111-111111111111"},{"uuid":"22222222-2222-4222-8222-222222222222","enabled":false},{"uuid":"33333333-3333-4333-8333-333333333333"}]}"#.utf8)
            .write(to: root.appendingPathComponent("helper/config.json"))
        let status = read(root)
        XCTAssertEqual(status.targetConfigured, true)
        XCTAssertEqual(status.targetCount, 2)
        XCTAssertFalse(String(describing: status).contains("11111111"))
    }

    func testSetupReadinessDoesNotRequireAnEnabledPersonButRetainsOtherChecks() throws {
        let root = try fixture()
        try Data(#"{"targets":[]}"#.utf8).write(to: root.appendingPathComponent("helper/config.json"))
        try writeState(root)
        var status = read(root)
        XCTAssertEqual(status.overall.level, .degraded)
        XCTAssertEqual(status.targetConfigured, false)
        XCTAssertTrue(status.setupReady)
        XCTAssertEqual(OverviewPresentation(status: status, hasRefreshed: true, history: nil,
                                            historyUnavailable: false, settings: nil).target, "Choose someone to watch")
        try Data(#"{"targets":[{"uuid":"11111111-1111-4111-8111-111111111111","enabled":false}]}"#.utf8)
            .write(to: root.appendingPathComponent("helper/config.json"))
        XCTAssertTrue(read(root).setupReady)
        XCTAssertFalse(read(root, running: .unavailable).setupReady)
        XCTAssertFalse(read(root, endpoint: .unavailable).setupReady)
        XCTAssertFalse(read(root, endpoint: .unknown).setupReady)
        XCTAssertFalse(read(root, agents: AgentStates(chrome: .available, watcher: .unavailable)).setupReady)
        try writeState(root, state: "degraded", reason: "page-unattached", gap: "2026-11-29T07:59:50.000Z")
        XCTAssertFalse(read(root).setupReady)
        try writeState(root, updated: "2026-11-29T07:59:30.000Z")
        XCTAssertFalse(read(root).setupReady)
        try writeState(root, updated: "2026-11-29T08:01:00.000Z")
        XCTAssertFalse(read(root).setupReady)
        try writeState(root)
        try Data(#"{"targets":[{"uuid":"invalid"}]}"#.utf8).write(to: root.appendingPathComponent("helper/config.json"))
        status = read(root)
        XCTAssertNil(status.targetConfigured)
        XCTAssertFalse(status.setupReady)
    }

    func testStaleDeadAgentsAndEndpointNeverGreen() throws {
        let root = try fixture()
        try writeState(root, updated: "2026-11-29T07:59:30.000Z")
        XCTAssertEqual(read(root).overall.level, .degraded)
        try writeState(root, updated: "2026-11-29T07:57:00.000Z")
        XCTAssertEqual(read(root).overall.level, .down)
        try writeState(root)
        XCTAssertEqual(read(root, running: .unavailable).overall.level, .down)
        XCTAssertEqual(read(root, running: .unknown).overall.level, .unknown)
        XCTAssertEqual(read(root, endpoint: .unavailable).overall.level, .degraded)
        XCTAssertEqual(read(root, endpoint: .unknown).overall.level, .unknown)
        XCTAssertEqual(read(root, agents: AgentStates(chrome: .unavailable, watcher: .available)).overall.level, .degraded)
        XCTAssertEqual(read(root, agents: AgentStates(chrome: .unknown, watcher: .available)).overall.level, .unknown)
    }

    func testMissingAndInconsistentStateIsNotHealthy() throws {
        let root = try fixture()
        XCTAssertEqual(read(root).overall.level, .unknown)
        try writeState(root, state: "healthy", reason: "none", gap: "2026-11-29T07:59:00.000Z")
        let result = read(root)
        XCTAssertEqual(result.overall.level, .unknown)
        XCTAssertFalse(result.diagnostics.isEmpty)
        try FileManager.default.removeItem(at: root.appendingPathComponent("helper/data/watch.lock"))
        XCTAssertEqual(read(root).watcher.level, .down)
    }

    func testInvalidTargetAndFutureHeartbeatCannotBeHealthy() throws {
        let root = try fixture()
        try writeState(root)
        try Data(#"{"targetUuid":"not-a-uuid","targetName":""}"#.utf8)
            .write(to: root.appendingPathComponent("helper/config.json"))
        var result = read(root)
        XCTAssertNil(result.targetConfigured)
        XCTAssertEqual(result.overall.level, .unknown)
        XCTAssertTrue(result.diagnostics.contains("Configured target is invalid."))
        try Data(#"{"targetUuid":"","targetName":"fixture name"}"#.utf8)
            .write(to: root.appendingPathComponent("helper/config.json"))
        try writeState(root, updated: "2026-11-29T08:01:00.000Z")
        result = read(root)
        XCTAssertEqual(result.targetConfigured, true)
        XCTAssertEqual(result.overall.level, .unknown)
        XCTAssertFalse(String(describing: result).contains("fixture name"))
    }
}
