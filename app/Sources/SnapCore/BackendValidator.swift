import Foundation
import Darwin
import CoreFoundation

public struct ValidationResult {
    public let status: Int32
    public let stdout: String
    public let stderr: String
    public let truncated: Bool
    public init(status: Int32, stdout: String, stderr: String, truncated: Bool = false) {
        self.status = status; self.stdout = stdout; self.stderr = stderr; self.truncated = truncated
    }
}

public enum ValidationRunnerError: Error {
    case capture(Int32), launch(Int), timeout, output
}

public protocol ValidationRunning {
    func run(node: String, arguments: [String]) throws -> ValidationResult
}

public struct ValidationProcessRunner: ValidationRunning {
    public init() {}
    public func run(node: String, arguments: [String]) throws -> ValidationResult {
        var files: [(URL, FileHandle)] = []
        defer { for (url, handle) in files { try? handle.close(); try? FileManager.default.removeItem(at: url) } }
        for _ in 0..<2 {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("snap-validation-\(UUID().uuidString)")
            let fd = open(url.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { throw ValidationRunnerError.capture(errno) }
            files.append((url, FileHandle(fileDescriptor: fd, closeOnDealloc: true)))
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: node)
        process.arguments = arguments
        process.environment = ["HOME": FileManager.default.homeDirectoryForCurrentUser.path,
                               "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = files[0].1
        process.standardError = files[1].1
        do { try process.run() } catch { throw ValidationRunnerError.launch((error as NSError).code) }
        let deadline = Date().addingTimeInterval(10)
        while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if process.isRunning {
            Darwin.kill(process.processIdentifier, SIGKILL)
            process.waitUntilExit()
            throw ValidationRunnerError.timeout
        }
        process.waitUntilExit()
        var outputs: [String] = []
        var truncated = false
        for (_, handle) in files {
            do {
                try handle.seek(toOffset: 0)
                let data = try handle.read(upToCount: 8193) ?? Data()
                if data.count > 8192 { truncated = true }
                guard let text = String(data: data.prefix(8192), encoding: .utf8) else { throw ValidationRunnerError.output }
                outputs.append(text)
            } catch { throw ValidationRunnerError.output }
        }
        return ValidationResult(status: process.terminationStatus, stdout: outputs[0], stderr: outputs[1], truncated: truncated)
    }
}

public struct ValidationFailure: LocalizedError {
    public let code: String
    public let message: String
    public let exitCode: Int32?
    public let stdoutSummary: String
    public let stderrSummary: String
    public var errorDescription: String? { message }
}

public struct BackendValidator {
    public let runner: ValidationRunning
    public init(runner: ValidationRunning = ValidationProcessRunner()) { self.runner = runner }

    private func safeReason(_ value: String?) -> String {
        guard let value else { return "Configuration is invalid or unreadable." }
        let labels = ["root configuration", "history configuration", "trigger configuration",
            "monitor configuration", "monitor.alerts configuration", "targets configuration", "target configuration",
            "target uuid", "target displayName", "target confirmed", "target enabled", "targetUuid", "targetName", "confirmedTargetUuid",
            "history.targetOnly", "history.eventTypes", "history.retentionDays", "history.jsonlAll",
            "trigger.enabled", "trigger.dryRun", "trigger.eventTypes", "trigger.cooldownSeconds", "trigger.timeoutSeconds",
            "trigger.shortcut", "trigger.script", "trigger.shortcutInputFields", "trigger.actions", "monitor.gapSeconds", "monitor.alerts.enabled", "monitor.alerts.dryRun",
            "monitor.alerts.cooldownSeconds", "monitor.alerts.timeoutSeconds"]
        var allowed = Set(labels.flatMap { ["Invalid \($0).", "\($0) must be a boolean."] })
        allowed.formUnion(["Cannot parse helper/config.json; expected JSON.",
            "Set a valid targetUuid or targetName in helper/config.json.", "trigger.script must be an absolute path.",
            "Enabling triggers requires matching targetUuid and confirmedTargetUuid, and a shortcut or script."])
        return allowed.contains(value) ? value : "Configuration is invalid or unreadable."
    }

    public func validate(node: String, checkout: URL, candidate: URL, helperDirectory: URL? = nil) throws -> Bool {
        let result: ValidationResult
        do {
            let helper = helperDirectory ?? checkout.appendingPathComponent("helper")
            result = try runner.run(node: node, arguments: [helper.appendingPathComponent("cli.js").path,
                                                           "config", "validate", candidate.path])
        } catch {
            let code: String, message: String
            switch error {
            case ValidationRunnerError.capture(let value):
                code = "capture_\(value)"; message = "Could not create private validation output files (errno \(value))."
            case ValidationRunnerError.launch(let value):
                code = "launch_\(value)"; message = "Could not start the watcher's Node executable (error \(value))."
            case ValidationRunnerError.timeout:
                code = "timeout"; message = "Backend validation timed out."
            default:
                code = "output_read"; message = "Could not read the backend validation output."
            }
            throw ValidationFailure(code: code, message: message, exitCode: nil, stdoutSummary: "Unavailable", stderrSummary: "Unavailable")
        }
        let objects = result.stdout.split(whereSeparator: \.isNewline).compactMap { line -> [String: Any]? in
            guard let data = String(line).data(using: .utf8) else { return nil }
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }
        let object = objects.count == 1 ? objects[0] : nil
        let flag = object?["valid"] as? NSNumber
        let validFlag: Bool? = flag.flatMap { CFGetTypeID($0) == CFBooleanGetTypeID() ? $0.boolValue : nil }
        let stdoutSummary = result.stdout.isEmpty ? "Empty" : validFlag.map { "Validation response: valid=\($0)" } ?? "Unrecognized output (contents withheld)"
        let stderrSummary = result.stderr.isEmpty ? "Empty" : (result.stderr.contains("Usage: node helper/cli.js") ? "CLI usage message" : "Output present (contents withheld)")
        func fail(_ code: String, _ message: String) -> ValidationFailure {
            ValidationFailure(code: code, message: message, exitCode: result.status,
                              stdoutSummary: stdoutSummary, stderrSummary: stderrSummary)
        }
        guard !result.truncated else { throw fail("output_truncated", "Backend validation output was too large.") }
        if result.status != 0 {
            if validFlag == false {
                throw fail("rejected", "Backend rejected the configuration: \(safeReason(object?["reason"] as? String))")
            }
            if result.stderr.contains("Usage: node helper/cli.js") {
                throw fail("unsupported", "Backend does not support config validation. Update the adopted checkout with git pull.")
            }
            throw fail("exit_nonzero", "Backend validation failed with exit code \(result.status).")
        }
        guard validFlag == true else { throw fail("invalid_response", "Backend returned an unrecognized validation response.") }
        return true
    }
}
