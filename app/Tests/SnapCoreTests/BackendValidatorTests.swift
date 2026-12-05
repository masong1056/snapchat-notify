import XCTest
@testable import SnapCore

private struct MockValidationRunner: ValidationRunning {
    let result: Result<ValidationResult, Error>
    func run(node: String, arguments: [String]) throws -> ValidationResult { try result.get() }
}

final class BackendValidatorTests: XCTestCase {
    private let path = URL(fileURLWithPath: "/tmp/fixture")
    private func validate(_ result: Result<ValidationResult, Error>) throws -> Bool {
        try BackendValidator(runner: MockValidationRunner(result: result)).validate(node: "/bin/node", checkout: path, candidate: path)
    }
    private func failure(_ result: Result<ValidationResult, Error>, code: String) -> ValidationFailure? {
        do { _ = try validate(result); XCTFail("Expected failure"); return nil }
        catch {
            let failure = error as? ValidationFailure
            XCTAssertEqual(failure?.code, code)
            return failure
        }
    }
    func testRunnerFailuresAreDistinct() {
        _ = failure(.failure(ValidationRunnerError.capture(13)), code: "capture_13")
        _ = failure(.failure(ValidationRunnerError.launch(2)), code: "launch_2")
        _ = failure(.failure(ValidationRunnerError.timeout), code: "timeout")
        _ = failure(.failure(ValidationRunnerError.output), code: "output_read")
    }
    func testOldBackendAndNonzeroExit() {
        let usage = ValidationResult(status: 1, stdout: "", stderr: "Usage: node helper/cli.js watch")
        let error = failure(.success(usage), code: "unsupported")
        XCTAssertTrue(error?.message.contains("git pull") == true)
        _ = failure(.success(ValidationResult(status: 3, stdout: #"{"valid":true}"#, stderr: "private secret")), code: "exit_nonzero")
    }
    func testRejectedAndUntrustedOutputAreSanitized() {
        let error = failure(.success(ValidationResult(status: 1, stdout: #"{"valid":false,"reason":"Invalid monitor.gapSeconds."}"#, stderr: "")), code: "rejected")
        XCTAssertTrue(error?.message.contains("monitor.gapSeconds") == true)
        let secret = "11111111-1111-1111-1111-111111111111"
        let untrusted = failure(.success(ValidationResult(status: 1, stdout: #"{"valid":false,"reason":"\#(secret)"}"#, stderr: secret)), code: "rejected")
        XCTAssertFalse(String(describing: untrusted).contains(secret))
    }
    func testSuccessRequiresZeroExitAndOneBooleanResponse() throws {
        XCTAssertTrue(try validate(.success(ValidationResult(status: 0, stdout: "Warning: harmless\n{\"valid\":true}\n", stderr: ""))))
        _ = failure(.success(ValidationResult(status: 0, stdout: #"{"valid":1}"#, stderr: "")), code: "invalid_response")
        _ = failure(.success(ValidationResult(status: 0, stdout: "{\"valid\":true}\n{\"valid\":false}", stderr: "")), code: "invalid_response")
        _ = failure(.success(ValidationResult(status: 0, stdout: #"{"valid":true}"#, stderr: "", truncated: true)), code: "output_truncated")
    }
}
