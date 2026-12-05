import XCTest
@testable import SnapCore

private final class FakeBrowser: BrowserSession {
    var checks = 0
    var opens = 0
    var urls: [URL] = []
    var failCheck = false
    func checkDedicatedProfile() throws {
        checks += 1
        if failCheck { throw ControlError.unavailable("not dedicated") }
    }
    func pageURLs() async throws -> [URL] { urls }
    func openWeb() async throws { opens += 1 }
}

final class OpenWebTests: XCTestCase {
    func testAlreadyOpenDoesNotCreateAnotherPage() async throws {
        let browser = FakeBrowser()
        browser.urls = [URL(string: "https://www.snapchat.com/web")!]
        let result = try await OpenWebController().open(using: browser)
        XCTAssertEqual(result, "Snapchat Web is already open.")
        XCTAssertEqual(browser.opens, 0)
        XCTAssertEqual(browser.checks, 1)
    }
    func testOpenRequiresDedicatedProfileAndChecksAgain() async throws {
        let browser = FakeBrowser()
        browser.urls = [URL(string: "https://example.com/web")!]
        _ = try await OpenWebController().open(using: browser)
        XCTAssertEqual(browser.checks, 2)
        XCTAssertEqual(browser.opens, 1)
        browser.failCheck = true
        do {
            _ = try await OpenWebController().open(using: browser)
            XCTFail("Should refuse")
        } catch { XCTAssertEqual(browser.opens, 1) }
    }
}
