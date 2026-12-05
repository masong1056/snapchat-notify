import XCTest
@testable import SnapCore

private struct CatalogRunner: ValidationRunning {
    let result: Result<ValidationResult, Error>
    func run(node: String, arguments: [String]) throws -> ValidationResult {
        XCTAssertEqual(node, "/usr/bin/shortcuts")
        XCTAssertEqual(arguments, ["list"])
        return try result.get()
    }
}

final class ShortcutCatalogTests: XCTestCase {
    func testListsNamesAndMarksDuplicates() throws {
        let result = ValidationResult(status: 0, stdout: "Second\nFirst\nFirst\n", stderr: "")
        let choices = try ShortcutCatalog(runner: CatalogRunner(result: .success(result))).list()
        XCTAssertEqual(choices.map(\.name), ["First", "Second"])
        XCTAssertEqual(choices.map(\.duplicate), [true, false])
    }

    func testFailureAndTruncatedOrInvalidOutputAreRejected() throws {
        for result in [
            ValidationResult(status: 1, stdout: "partial", stderr: "private"),
            ValidationResult(status: 0, stdout: "partial", stderr: "", truncated: true),
            ValidationResult(status: 0, stdout: "bad\rname", stderr: "")
        ] {
            XCTAssertThrowsError(try ShortcutCatalog(runner: CatalogRunner(result: .success(result))).list())
        }
        XCTAssertThrowsError(try ShortcutCatalog(runner: CatalogRunner(result: .failure(ValidationRunnerError.timeout))).list())
        let empty = ValidationResult(status: 0, stdout: "", stderr: "")
        XCTAssertTrue(try ShortcutCatalog(runner: CatalogRunner(result: .success(empty))).list().isEmpty)
    }

    func testNamesThatChangeWhenTrimmedCannotBeSelected() throws {
        let output = ValidationResult(status: 0, stdout: "Name\n Name \n Other \n", stderr: "")
        let choices = try ShortcutCatalog(runner: CatalogRunner(result: .success(output))).list()
        XCTAssertEqual(choices.count, 3)
        XCTAssertTrue(choices.allSatisfy(\.duplicate))
    }
}
