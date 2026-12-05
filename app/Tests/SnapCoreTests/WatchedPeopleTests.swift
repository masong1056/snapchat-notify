import XCTest
@testable import SnapCore

final class WatchedPeopleTests: XCTestCase {
    private let signal = "11111111-1111-4111-8111-111111111111"

    private func contact(_ handle: String, _ name: String, selected: Bool) -> Contact {
        Contact(handle: handle, displayName: name, lastSeen: nil, count: 1, selected: selected,
                multipleNames: false, duplicateName: false)
    }

    func testSignalOnlyPersonWithoutContactRecordIsListedWithNeutralLabel() {
        let targets = [WatchedTarget(uuid: signal, displayName: "", confirmed: true)]
        let pending = WatchedPeople.pending(targets: targets, contacts: [])
        XCTAssertEqual(pending.map(\.label), ["Unnamed person 1"])
        XCTAssertEqual(WatchedPeople.names(targets: targets, contacts: []), ["Unnamed person 1"])
    }

    func testLabelNeverExposesSignalAndKeepsOptionalName() {
        XCTAssertEqual(WatchedPeople.label(for: WatchedTarget(uuid: signal, displayName: signal, confirmed: true), index: 2),
                       "Unnamed person 3")
        XCTAssertEqual(WatchedPeople.label(for: WatchedTarget(uuid: signal, displayName: " Sam ", confirmed: true), index: 0), "Sam")
    }

    func testObservedSelectedPeopleAreNotDuplicated() {
        let targets = [WatchedTarget(uuid: "", displayName: "Alex", confirmed: true),
                       WatchedTarget(uuid: signal, displayName: "", confirmed: true)]
        let contacts = [contact("a", "Alex", selected: true), contact("b", "Other", selected: false)]
        XCTAssertEqual(WatchedPeople.pending(targets: targets, contacts: contacts).map(\.index), [1])
        XCTAssertEqual(WatchedPeople.names(targets: targets, contacts: contacts), ["Alex", "Unnamed person 2"])
    }

    func testRenamedContactStillCountsAsMatchedByNumberOfSelectedContacts() {
        let targets = [WatchedTarget(uuid: "", displayName: "Old name", confirmed: true),
                       WatchedTarget(uuid: signal, displayName: "", confirmed: true)]
        let contacts = [contact("a", "Nickname", selected: true)]
        XCTAssertEqual(WatchedPeople.pending(targets: targets, contacts: contacts).map(\.index), [1])
    }

    func testPausedPersonIsListedButNotNamedInOverview() {
        let targets = [WatchedTarget(uuid: signal, displayName: "Sam", confirmed: true, enabled: false)]
        XCTAssertEqual(WatchedPeople.pending(targets: targets, contacts: []).map(\.enabled), [false])
        XCTAssertEqual(WatchedPeople.names(targets: targets, contacts: []), [])
    }

    func testOverviewDetailLimitsNames() {
        XCTAssertNil(WatchedPeople.overviewDetail(names: []))
        XCTAssertEqual(WatchedPeople.overviewDetail(names: ["A", "B"]), "A, B")
        XCTAssertEqual(WatchedPeople.overviewDetail(names: ["A", "B", "C", "D", "E"]), "A, B, C and 2 more")
    }
}
