import XCTest
@testable import SnapCore

final class ChromeListenerIdentityTests: XCTestCase {
    private let profile = "/profile"
    private var good: [String] { ["--remote-debugging-port=9222", "--user-data-dir=\(profile)"] }

    private func verdict(_ path: String?, _ args: [String]? = nil, installed: Bool = true) -> ChromeListenerVerdict {
        ChromeListenerIdentity.verdict(path: path, arguments: args ?? good, profile: profile, installedChromeExists: installed)
    }

    func testExactExecutableAndProfileIsVerified() {
        XCTAssertEqual(verdict(ChromeListenerIdentity.executable), .verified)
    }
    func testExactExecutableWithWrongProfileOrPortIsRefused() {
        XCTAssertEqual(verdict(ChromeListenerIdentity.executable, ["--remote-debugging-port=9222"]), .wrongProfile)
        XCTAssertEqual(verdict(ChromeListenerIdentity.executable, ["--user-data-dir=\(profile)"]), .wrongProfile)
    }
    func testOldBinaryWithDedicatedProfileIsReportedAsUpdatedWhileRunning() {
        XCTAssertEqual(verdict(nil), .updatedWhileRunning)
        XCTAssertEqual(verdict("/Applications/Google Chrome.app.old/Contents/MacOS/Google Chrome"), .updatedWhileRunning)
    }
    func testOtherExecutablesAreNeverToleratedAsUpdated() {
        XCTAssertEqual(verdict("/tmp/evil"), .wrongExecutable)
        XCTAssertEqual(verdict("/usr/bin/python3"), .wrongExecutable)
        XCTAssertEqual(verdict(nil, ["--remote-debugging-port=9222"]), .wrongExecutable)
        XCTAssertEqual(verdict("/x/Contents/MacOS/Google Chrome", ["--user-data-dir=/other", "--remote-debugging-port=9222"]), .wrongExecutable)
        XCTAssertEqual(verdict(nil, installed: false), .wrongExecutable)
    }
    func testGuidanceMessageIsRecognised() {
        XCTAssertTrue(ControlError.unavailable(ChromeListenerIdentity.updatedWhileRunningMessage).isChromeUpdatedWhileRunning)
        XCTAssertFalse(ControlError.unavailable("other").isChromeUpdatedWhileRunning)
        XCTAssertFalse(ControlError.failed(ChromeListenerIdentity.updatedWhileRunningMessage).isChromeUpdatedWhileRunning)
    }
}
