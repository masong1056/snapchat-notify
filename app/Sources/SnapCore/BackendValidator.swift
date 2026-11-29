import Foundation
import Darwin

public struct BackendValidator {
    public init() {}
    public func validate(node: String, checkout: URL, candidate: URL) throws -> Bool {
        let outputFile = FileManager.default.temporaryDirectory.appendingPathComponent("snap-validation-\(UUID().uuidString)")
        let fd = open(outputFile.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw SettingsError.validation }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? output.close(); try? FileManager.default.removeItem(at: outputFile) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: node)
        process.arguments = [checkout.appendingPathComponent("helper/cli.js").path, "config", "validate", candidate.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { throw SettingsError.validation }
        let deadline = Date().addingTimeInterval(10)
        while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if process.isRunning {
            Darwin.kill(process.processIdentifier, SIGKILL)
            process.waitUntilExit()
            throw SettingsError.validation
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0,
              let data = try? Data(contentsOf: outputFile), data.count <= 1024,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let valid = json["valid"] as? Bool, valid, json.count == 1 else { return false }
        return true
    }
}
