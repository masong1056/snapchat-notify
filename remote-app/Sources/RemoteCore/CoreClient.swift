import Foundation

/// Runs a program with no shell, a time limit and size caps, and returns what it printed.
public struct ProcessOutput: Sendable {
    public let status: Int32
    public let stdout: Data
    public let stderr: Data
    public let truncated: Bool
}

public enum ProcessRunner {
    private final class Capture: @unchecked Sendable {
        private let lock = NSLock()
        private var bytes = Data()
        private var over = false
        func append(_ part: Data, limit: Int) {
            lock.withLock { if bytes.count + part.count <= limit { bytes.append(part) } else { over = true } }
        }
        var data: Data { lock.withLock { bytes } }
        var exceeded: Bool { lock.withLock { over } }
    }

    private final class Handle: @unchecked Sendable {
        let process = Process()
        private let lock = NSLock()
        private var cancelled = false
        func cancel() {
            lock.withLock {
                cancelled = true
                if process.isRunning { process.terminate() }
            }
        }
        var wasCancelled: Bool { lock.withLock { cancelled } }
    }

    /// Starts the program, waits, and kills it on timeout or when the calling task is cancelled.
    public static func run(executable: String, arguments: [String], environment: [String: String],
                           timeout: TimeInterval, stdoutLimit: Int = 1_048_576) async throws -> ProcessOutput {
        let handle = Handle()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let process = handle.process
                    process.executableURL = URL(fileURLWithPath: executable)
                    process.arguments = arguments
                    process.environment = environment
                    let out = Pipe(), err = Pipe()
                    process.standardOutput = out
                    process.standardError = err
                    process.standardInput = FileHandle.nullDevice
                    do { try process.run() } catch {
                        continuation.resume(throwing: RemoteError.coreMissing)
                        return
                    }
                    if handle.wasCancelled { process.terminate() }
                    try? out.fileHandleForWriting.close()
                    try? err.fileHandleForWriting.close()
                    let stdout = Capture(), stderr = Capture()
                    let group = DispatchGroup()
                    for (pipe, sink, limit) in [(out, stdout, stdoutLimit), (err, stderr, 8192)] {
                        group.enter()
                        DispatchQueue.global(qos: .utility).async {
                            while true {
                                let part = pipe.fileHandleForReading.readData(ofLength: 8192)
                                if part.isEmpty { break }
                                sink.append(part, limit: limit)
                            }
                            group.leave()
                        }
                    }
                    let deadline = Date().addingTimeInterval(timeout)
                    while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
                    if process.isRunning {
                        Darwin.kill(process.processIdentifier, SIGKILL)
                        process.waitUntilExit()
                        _ = group.wait(timeout: .now() + 2)
                        continuation.resume(throwing: RemoteError.timeout)
                        return
                    }
                    process.waitUntilExit()
                    _ = group.wait(timeout: .now() + 2)
                    continuation.resume(returning: ProcessOutput(status: process.terminationStatus, stdout: stdout.data,
                                                                  stderr: stderr.data, truncated: stdout.exceeded))
                }
            }
        } onCancel: {
            handle.cancel()
        }
    }
}

/// Talks to the bundled Go listener core by running its commands. No secrets pass through here except the one-time
/// pairing code, which is given as a command argument for the few seconds the pairing call runs.
public struct CoreClient: Sendable {
    public typealias Runner = @Sendable (_ arguments: [String], _ timeout: TimeInterval) async throws -> ProcessOutput
    private let runner: Runner

    public init(runner: @escaping Runner) { self.runner = runner }

    public init(binary: URL, directory: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        let path = binary.path
        self.runner = { arguments, timeout in
            guard FileManager.default.isExecutableFile(atPath: path) else { throw RemoteError.coreMissing }
            return try await ProcessRunner.run(executable: path, arguments: ["--dir", directory.path] + arguments,
                                               environment: ["HOME": home.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"],
                                               timeout: timeout)
        }
    }

    /// The core writes "Error: <sentence>" for problems it can explain. Only that sentence is shown, shortened.
    static func failure(_ output: ProcessOutput) -> RemoteError {
        let text = String(decoding: output.stderr, as: UTF8.self)
        for raw in text.split(separator: "\n") where raw.hasPrefix("Error: ") {
            let sentence = String(raw.dropFirst(7)).unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
            let line = String(String.UnicodeScalarView(sentence)).trimmingCharacters(in: .whitespaces)
            if !line.isEmpty { return .message(String(line.prefix(300))) }
        }
        return .message("The listener couldn't finish that. Try again.")
    }

    private func call(_ arguments: [String], timeout: TimeInterval = 30) async throws -> Data {
        let output = try await runner(arguments, timeout)
        guard output.status == 0 else { throw Self.failure(output) }
        guard !output.truncated else { throw RemoteError.invalid }
        return output.stdout
    }

    public func status() async throws -> CoreStatus { try CoreStatus.parse(try await call(["status", "--json"], timeout: 30)) }
    public func commands() async throws -> [RemoteCommand] { try RemoteCommand.parseList(try await call(["commands", "list", "--json"])) }

    /// First contact: returns the server's certificate fingerprint in the short form the server shows.
    public func discover(address: String) async throws -> String {
        guard Input.serverAddress(address) != nil else { throw RemoteError.message("Enter the server's address, like 100.64.0.1:47631.") }
        let data = try await call(["discover", address], timeout: 30)
        let line = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard line.hasPrefix("Server fingerprint: ") else { throw RemoteError.invalid }
        let fingerprint = String(line.dropFirst("Server fingerprint: ".count))
        guard fingerprint.range(of: "^[0-9a-f ]{12,40}$", options: .regularExpression) != nil else { throw RemoteError.invalid }
        return fingerprint
    }

    /// Waits for the owner to approve (up to 6 minutes). Cancelling the calling task stops it.
    public func pair(address: String, code: String, fingerprint: String, nickname: String) async throws {
        guard let address = Input.serverAddress(address) else { throw RemoteError.message("Enter the server's address, like 100.64.0.1:47631.") }
        guard let code = Input.pairingCode(code) else { throw RemoteError.message("The code is 8 letters and numbers, like ABCD-2345.") }
        guard let fingerprint = Input.fingerprint(fingerprint) else {
            throw RemoteError.message("Type the fingerprint exactly as the server's screen shows it (at least 12 characters).")
        }
        var arguments = ["pair", "--server", address, "--code", code, "--fingerprint", fingerprint]
        let name = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { arguments += ["--name", String(name.prefix(64))] }
        _ = try await call(arguments, timeout: 6 * 60 + 30)
    }

    public func add(_ draft: CommandDraft) async throws { _ = try await call(try draft.arguments()) }

    public func setEnabled(_ id: String, enabled: Bool) async throws {
        _ = try await call(["commands", enabled ? "enable" : "disable", try Self.validId(id)])
    }

    public func remove(_ id: String) async throws { _ = try await call(["commands", "remove", try Self.validId(id)]) }

    /// Runs one command as if an event arrived, so the person can see it work.
    public func test(_ id: String) async throws { _ = try await call(["commands", "test", try Self.validId(id)], timeout: 700) }

    public func forget() async throws { _ = try await call(["forget"], timeout: 60) }

    static func validId(_ id: String) throws -> String {
        guard id.range(of: "^[0-9a-f]{8}$", options: .regularExpression) != nil else { throw RemoteError.invalid }
        return id
    }
}
