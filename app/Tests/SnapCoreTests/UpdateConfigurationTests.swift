import XCTest

/// Guards the Sparkle update settings in the app's Info.plist, since a wrong key silently breaks updates.
final class UpdateConfigurationTests: XCTestCase {
    private func plist() throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Info.plist")
        let data = try Data(contentsOf: url)
        return try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    func testFeedIsHTTPSGitHubReleasesAppcast() throws {
        let feed = try XCTUnwrap(try plist()["SUFeedURL"] as? String)
        let url = try XCTUnwrap(URL(string: feed))
        XCTAssertEqual(url.scheme, "https")
        XCTAssertEqual(url.host, "github.com")
        XCTAssertEqual(url.lastPathComponent, "appcast.xml")
    }

    func testPublicKeyIsA32ByteEd25519Key() throws {
        let key = try XCTUnwrap(try plist()["SUPublicEDKey"] as? String)
        XCTAssertEqual(Data(base64Encoded: key)?.count, 32)
    }

    func testChecksAreAutomaticButInstallingAlwaysAsks() throws {
        let info = try plist()
        XCTAssertEqual(info["SUEnableAutomaticChecks"] as? Bool, true)
        XCTAssertEqual(info["SUAutomaticallyUpdate"] as? Bool, false)
        XCTAssertEqual(info["SUAllowsAutomaticUpdates"] as? Bool, false)
        XCTAssertEqual(info["SUSendProfileInfo"] as? Bool, false)
    }

    func testBuildNumberIsAWholeNumber() throws {
        let build = try XCTUnwrap(try plist()["CFBundleVersion"] as? String)
        XCTAssertNotNil(Int(build))
    }
}
