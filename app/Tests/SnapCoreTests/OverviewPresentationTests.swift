import XCTest
@testable import SnapCore

final class OverviewPresentationTests: XCTestCase {
    private func status(_ level: Level, chrome: Level = .unverified, page: Level = .unverified,
                        target: Bool? = true) -> Status {
        Status(overall: Signal(level, "private UUID watcher SQLite"),
               watcher: Signal(.unverified, "watcher"), chrome: Signal(chrome, "private-port-marker"),
               page: Signal(page, "page"), recovery: Signal(.unverified, "agent"),
               agents: AgentStates(chrome: .available, watcher: .available), targetConfigured: target,
               updatedAt: nil, lastHealthyAt: nil, gapStartedAt: nil, gapDuration: nil,
               lastGapDuration: nil, gapReason: "private UUID", diagnostics: ["private UUID"])
    }

    private func history(result: String?, target: Bool = true) -> HistorySnapshot {
        let event = EventRow(id: 1, observedAt: Date(timeIntervalSince1970: 0), type: .chat,
                             isTarget: target, automation: [], contactLabel: nil)
        return HistorySnapshot(events: [event], health: [], lastEvent: event, lastShortcut: nil,
                               lastShortcutResult: result.map { ShortcutResult(observedAt: event.observedAt, label: $0) },
                               contactLabelsUnavailable: false)
    }

    private func settings(_ trigger: String) throws -> SettingsDraft {
        try ConfigDocument(data: Data("{\"targetName\":\"fixture\",\"trigger\":\(trigger)}".utf8)).initial
    }

    func testStatusUsesEvidenceAndNeverCopiesBackendDetails() {
        let checking = OverviewPresentation(status: nil, hasRefreshed: false, history: nil,
                                            historyUnavailable: false, settings: nil)
        XCTAssertEqual(checking.tone, .checking)
        XCTAssertEqual(checking.headline, "Checking monitoring…")
        let unavailable = OverviewPresentation(status: nil, hasRefreshed: true, history: nil,
                                               historyUnavailable: true, settings: nil)
        XCTAssertEqual(unavailable.tone, .attention)
        XCTAssertEqual(unavailable.activity, "Activity history is unavailable")
        for (level, expected) in [(Level.healthy, OverviewTone.good), (.degraded, .caution),
                                  (.down, .attention), (.unknown, .attention), (.unverified, .attention)] {
            let result = OverviewPresentation(status: status(level), hasRefreshed: true, history: nil,
                                              historyUnavailable: false, settings: nil)
            XCTAssertEqual(result.tone, expected)
            let visible = [result.headline, result.explanation, result.browser, result.snapchat, result.target].joined()
            XCTAssertFalse(visible.contains("UUID"))
            XCTAssertFalse(visible.contains("watcher"))
            XCTAssertFalse(visible.contains("private-port-marker"))
        }
        let good = OverviewPresentation(status: status(.healthy), hasRefreshed: true, history: nil,
                                        historyUnavailable: false, settings: nil)
        XCTAssertTrue(good.explanation.contains("cannot be confirmed"))
        XCTAssertEqual(good.snapchat, "Snapchat page reported connected")
        let warning = OverviewPresentation(status: status(.healthy), hasRefreshed: true, history: nil,
                                           historyUnavailable: false, settings: nil, requiresAttention: true)
        XCTAssertEqual(warning.tone, .attention)
        XCTAssertEqual(warning.headline, "Something needs attention")
        let missing = OverviewPresentation(status: status(.degraded, chrome: .down, page: .unknown, target: false),
                                           hasRefreshed: true, history: nil, historyUnavailable: false, settings: nil)
        XCTAssertEqual(missing.browser, "Browser isn’t responding")
        XCTAssertEqual(missing.snapchat, "Snapchat connection is unknown")
        XCTAssertEqual(missing.target, "Choose someone to watch")
    }

    func testLatestOutcomeAndNonTargetAreNotMisrepresented() {
        let cases = ["Shortcut: Succeeded": "Shortcut reported success",
                     "Shortcut: Failed": "Shortcut failed", "Shortcut: Timed out": "Shortcut timed out",
                     "Shortcut: State error": "Shortcut needs attention", "Shortcut: Started": "Shortcut started",
                     "Shortcut: Dry run": "Shortcut was tested without running",
                     "Shortcut: Cooldown": "Waiting before running another Shortcut",
                     "Shortcut: Overlap": "Shortcut skipped while another was running",
                     "Shortcut: Duplicate": "Duplicate Shortcut request skipped",
                     "unexpected": "Shortcut result is unknown"]
        for (input, expected) in cases {
            let result = OverviewPresentation(status: status(.healthy), hasRefreshed: true,
                                              history: history(result: input, target: false),
                                              historyUnavailable: false, settings: nil)
            XCTAssertEqual(result.shortcut, expected)
            XCTAssertTrue(result.activity.contains("other or unconfirmed"))
        }

        let empty = HistorySnapshot(events: [], health: [], lastEvent: nil, lastShortcut: nil,
                                    lastShortcutResult: nil, contactLabelsUnavailable: false)
        let result = OverviewPresentation(status: status(.healthy), hasRefreshed: true, history: empty,
                                          historyUnavailable: false, settings: nil)
        XCTAssertEqual(result.activity, "No activity recorded yet")
        XCTAssertEqual(result.shortcut, "No Shortcut result recorded yet")
        let labeled = EventRow(id: 2, observedAt: Date(timeIntervalSince1970: 0), type: .chat,
                               isTarget: true, automation: [], contactLabel: "Example")
        let labeledHistory = HistorySnapshot(events: [labeled], health: [], lastEvent: labeled, lastShortcut: nil,
                                             lastShortcutResult: nil, contactLabelsUnavailable: false)
        let labeledResult = OverviewPresentation(status: status(.healthy), hasRefreshed: true, history: labeledHistory,
                                                 historyUnavailable: false, settings: nil)
        XCTAssertEqual(labeledResult.activity, "Chat linked to Example")
    }

    func testMultiplePeopleUseCurrentStatusCountWithoutClaimingDelivery() {
        var current = status(.healthy)
        current.targetCount = 3
        let result = OverviewPresentation(status: current, hasRefreshed: true, history: nil,
                                          historyUnavailable: false, settings: nil)
        XCTAssertEqual(result.target, "3 people selected")
    }

    func testSavedSettingsDescribeOffDryRunShortcutAndScript() throws {
        for (json, expected) in [
            (#"{"enabled":false}"#, "Last loaded settings: automatic actions are off"),
            (#"{"enabled":true,"dryRun":true}"#, "Last loaded settings: test mode is on; actions won’t run"),
            (#"{"enabled":true,"dryRun":false,"shortcut":"fixture"}"#, "Last loaded settings: Shortcut is enabled"),
            (#"{"enabled":true,"dryRun":false,"script":"/tmp/fixture"}"#, "Last loaded settings: a script is enabled, not a Shortcut"),
            (#"{"enabled":true,"dryRun":false,"actions":[{"id":"a","label":"A","kind":"shortcut","shortcut":"x"},{"id":"b","label":"B","kind":"shortcut","shortcut":"y"}]}"#, "Last loaded settings: 2 Shortcuts are enabled"),
            (#"{"enabled":true,"dryRun":false,"actions":[{"id":"a","label":"A","kind":"shortcut","shortcut":"x"},{"id":"b","label":"B","kind":"script","script":"/tmp/y"}]}"#, "Last loaded settings: 2 actions are enabled (1 Shortcut, 1 script)"),
            (#"{"enabled":true,"dryRun":false}"#, "Last loaded settings: action needs attention")
        ] {
            let result = OverviewPresentation(status: status(.healthy), hasRefreshed: true, history: nil,
                                              historyUnavailable: false, settings: try settings(json))
            XCTAssertEqual(result.savedAutomation, expected)
        }
    }
}
