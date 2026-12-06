import XCTest
@testable import SnapCore

final class NavigationTests: XCTestCase {
    func testModeDefaultsAndPersistsWithoutBackendState() throws {
        let suite = "snap-modes-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(InterfaceNavigation.mode(stored: defaults.string(forKey: InterfaceNavigation.preferenceKey)), .simple)
        defaults.set(InterfaceMode.advanced.rawValue, forKey: InterfaceNavigation.preferenceKey)
        XCTAssertEqual(InterfaceNavigation.mode(stored: defaults.string(forKey: InterfaceNavigation.preferenceKey)), .advanced)
        defaults.set("invalid", forKey: InterfaceNavigation.preferenceKey)
        XCTAssertEqual(InterfaceNavigation.mode(stored: defaults.string(forKey: InterfaceNavigation.preferenceKey)), .simple)
    }

    func testVisibilityAndLanding() {
        XCTAssertEqual(InterfaceNavigation.sections(for: .simple), [.dashboard, .contacts, .settings])
        XCTAssertEqual(Set(InterfaceNavigation.sections(for: .advanced)), Set(AppSection.allCases))
        XCTAssertEqual(InterfaceNavigation.landing(.history, in: .simple), .dashboard)
        XCTAssertEqual(InterfaceNavigation.landing(.diagnostics, in: .simple), .dashboard)
        XCTAssertEqual(InterfaceNavigation.landing(.settings, in: .simple), .settings)
        XCTAssertEqual(InterfaceNavigation.landing(.history, in: .advanced), .history)
        XCTAssertEqual(InterfaceNavigation.landing(.remote, in: .simple), .dashboard)
        XCTAssertEqual(InterfaceNavigation.landing(.remote, in: .advanced), .remote)
        XCTAssertFalse(InterfaceNavigation.sections(for: .simple).contains(.remote))
        XCTAssertEqual(AppSection.allCases.map(\.title), ["Overview", "People", "Settings", "Activity", "Diagnostics", "Remote Devices"])
        XCTAssertEqual(Set(AppSection.allCases.map(\.symbol)).count, AppSection.allCases.count)
    }

    func testAttentionAlwaysOpensAdvancedDestination() {
        for (attention, expected) in [(AttentionDestination.monitoring, AppSection.diagnostics),
                                      (.recovery, .diagnostics), (.settings, .settings), (.contacts, .contacts),
                                      (.history, .history)] {
            let (mode, section) = InterfaceNavigation.attention(attention)
            XCTAssertEqual(mode, .advanced)
            XCTAssertEqual(section, expected)
            XCTAssertTrue(InterfaceNavigation.sections(for: mode).contains(section))
        }
    }

    func testKeyboardNavigationPreservesModeUnlessDestinationRequiresAdvanced() {
        for section in AppSection.allCases {
            let (mode, destination) = InterfaceNavigation.navigate(to: section, in: .simple)
            XCTAssertEqual(destination, section)
            XCTAssertEqual(mode, InterfaceNavigation.sections(for: .simple).contains(section) ? .simple : .advanced)
            let (advanced, advancedDestination) = InterfaceNavigation.navigate(to: section, in: .advanced)
            XCTAssertEqual(advanced, .advanced)
            XCTAssertEqual(advancedDestination, section)
        }
    }
}
