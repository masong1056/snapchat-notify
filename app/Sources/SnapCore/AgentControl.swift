import Foundation
import Darwin
import CryptoKit

public enum ControlError: LocalizedError {
    case unavailable(String), failed(String), timedOut(String)
    public var errorDescription: String? {
        switch self {
        case .unavailable(let message), .failed(let message), .timedOut(let message): return message
        }
    }
    public var diagnosticCode: String {
        switch self {
        case .unavailable(let message):
            switch message {
            case "Agent file is not a regular file.": return "agent_not_regular"
            case "Agent ownership manifest is missing; refusing to control the agent.": return "manifest_missing"
            case "Agent ownership manifest is unreadable or invalid.": return "manifest_invalid"
            case "Agent is not owned by this checkout.": return "ownership_mismatch"
            case "Agent file changed; refusing to control it.": return "plist_hash_mismatch"
            case "Loaded agent does not match the owned agent file; refusing to control it.": return "loaded_path_mismatch"
            case "Watcher agent arguments do not match this checkout; cannot verify Node.": return "node_arguments_mismatch"
            case "The Node executable recorded by the watcher agent is unavailable or not executable.": return "node_unavailable"
            case ChromeListenerIdentity.updatedWhileRunningMessage: return "chrome_updated_while_running"
            default: return "agent_unavailable"
            }
        case .failed: return "command_failed"
        case .timedOut: return "command_timeout"
        }
    }
}

public protocol CommandRunning {
    func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) throws -> Int32
    func capture(_ executable: String, _ arguments: [String], timeout: TimeInterval) throws -> (Int32, String)
}

public struct ProcessRunner: CommandRunning {
    public init() {}
    public func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) throws -> Int32 {
        try execute(executable, arguments, timeout: timeout, output: FileHandle.nullDevice)
    }
    public func capture(_ executable: String, _ arguments: [String], timeout: TimeInterval) throws -> (Int32, String) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("snap-command-\(UUID().uuidString)")
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw ControlError.failed("Cannot capture local command output.") }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? output.close(); try? FileManager.default.removeItem(at: url) }
        let code = try execute(executable, arguments, timeout: timeout, output: output)
        let data = try Data(contentsOf: url)
        guard data.count <= 1_048_576, let text = String(data: data, encoding: .utf8) else {
            throw ControlError.failed("Invalid local command output.")
        }
        return (code, text)
    }
    private func execute(_ executable: String, _ arguments: [String], timeout: TimeInterval, output: FileHandle) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { throw ControlError.failed("Could not run a required local command.") }
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if process.isRunning {
            Darwin.kill(process.processIdentifier, SIGKILL)
            process.waitUntilExit()
            throw ControlError.timedOut("A local command timed out.")
        }
        process.waitUntilExit()
        return process.terminationStatus
    }
}

public enum Agent: String, CaseIterable {
    case chrome = "com.snapchat-notify.chrome", watcher = "com.snapchat-notify.watcher"
}

enum ManagedChromeArguments {
    static let firstRunFlags = ["--no-first-run", "--no-default-browser-check"]
}

public protocol AgentClient {
    func installed(_ agent: Agent) throws -> Bool
    func loaded(_ agent: Agent) throws -> Bool
    func bootstrap(_ agent: Agent) throws
    func bootout(_ agent: Agent) throws
    func kickstart(_ agent: Agent) throws
    func verifyExecution() throws
}
public extension AgentClient { func verifyExecution() throws {} }

/// Only agents owned by the selected checkout may be controlled.
public struct LaunchctlClient: AgentClient {
    public let checkout: URL
    public let home: URL
    public let uid: UInt32
    public let runner: CommandRunning
    public init(checkout: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser,
                uid: UInt32 = getuid(), runner: CommandRunning = ProcessRunner()) {
        self.checkout = checkout.standardizedFileURL
        self.home = home.standardizedFileURL
        self.uid = uid
        self.runner = runner
    }
    private var domain: String { "gui/\(uid)" }
    public var isManaged: Bool {
        checkout == home.appendingPathComponent("Library/Application Support/SnapchatNotify").standardizedFileURL
    }
    public var helperDirectory: URL {
        checkout.appendingPathComponent(isManaged ? "runtime/helper" : "helper", isDirectory: true)
    }
    private func plist(_ agent: Agent) -> URL {
        home.appendingPathComponent("Library/LaunchAgents/\(agent.rawValue).plist")
    }
    private struct Manifest: Decodable {
        struct Entry: Decodable { let label: String; let file: String; let hash: String }
        let version: Int
        let items: [Entry]
    }
    private func ownedData(_ agent: Agent) throws -> Data? {
        let file = plist(agent)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        do {
            let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
            guard attrs[.type] as? FileAttributeType == .typeRegular else {
                throw ControlError.unavailable("Agent file is not a regular file.")
            }
            let manifestPath = checkout.appendingPathComponent("helper/data/agents.json")
            guard FileManager.default.fileExists(atPath: manifestPath.path) else {
                throw ControlError.unavailable("Agent ownership manifest is missing; refusing to control the agent.")
            }
            guard let manifestData = try? Data(contentsOf: manifestPath),
                  let manifest = try? JSONDecoder().decode(Manifest.self, from: manifestData) else {
                throw ControlError.unavailable("Agent ownership manifest is unreadable or invalid.")
            }
            guard manifest.version == 1, let entry = manifest.items.first(where: { $0.label == agent.rawValue }),
                  entry.file == file.path else { throw ControlError.unavailable("Agent is not owned by this checkout.") }
            let data = try Data(contentsOf: file)
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard digest == entry.hash else { throw ControlError.unavailable("Agent file changed; refusing to control it.") }
            return data
        } catch let error as ControlError { throw error }
        catch { throw ControlError.unavailable("Cannot verify agent ownership for this checkout.") }
    }
    public func installed(_ agent: Agent) throws -> Bool { try ownedData(agent) != nil }
    public func verifyExecution() throws {
        guard isManaged else { return }
        var metadata = stat()
        let removal = home.appendingPathComponent("Library/Application Support/SnapchatNotify-uninstall.json")
        if lstat(removal.path, &metadata) == 0 || errno != ENOENT {
            throw ControlError.unavailable("App data removal is in progress; monitoring cannot be started.")
        }
        _ = try chromeProfilePath()
    }
    public func chromeProfilePath() throws -> String {
        let legacy = home.appendingPathComponent("SnapChrome").path
        guard isManaged else { return legacy }
        _ = try nodePath()
        let manifestData = try Data(contentsOf: checkout.appendingPathComponent("runtime/manifest.json"))
        let manifestHash = SHA256.hash(data: manifestData).map { String(format: "%02x", $0) }.joined()
        let managed = checkout.appendingPathComponent("chrome-profile").path
        guard let data = try ownedData(.chrome),
              let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              plist["Label"] as? String == Agent.chrome.rawValue,
              let args = plist["ProgramArguments"] as? [String], [9, 11].contains(args.count),
              let profile = [legacy, managed].first(where: { args[7] == "--user-data-dir=\($0)" }),
              let environment = plist["EnvironmentVariables"] as? [String: String] else {
            throw ControlError.unavailable("Managed Chrome agent arguments could not be verified.")
        }
        let previous = [checkout.appendingPathComponent("runtime/node").path,
                       helperDirectory.appendingPathComponent("agent-runner.js").path,
                       checkout.appendingPathComponent("helper/data/agent-logs/chrome").path, "quiet",
                       "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
                       "--remote-debugging-address=127.0.0.1", "--remote-debugging-port=9222",
                       "--user-data-dir=\(profile)", "https://www.snapchat.com/web"]
        let current = Array(previous.dropLast()) + ManagedChromeArguments.firstRunFlags + ["https://www.snapchat.com/web"]
        guard (args == previous || (profile == managed && args == current)),
              environment == ["HOME": home.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                              "SNAP_HOME": checkout.appendingPathComponent("helper").path,
                              "SNAP_RUNTIME_SHA256": manifestHash] else {
            throw ControlError.unavailable("Managed Chrome agent arguments could not be verified.")
        }
        return profile
    }
    public func nodePath() throws -> String {
        guard let data = try ownedData(.watcher) else {
            throw ControlError.unavailable("Watcher agent plist is missing; cannot find its Node executable.")
        }
        guard let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              plist["Label"] as? String == Agent.watcher.rawValue,
              let args = plist["ProgramArguments"] as? [String], args.count >= 7,
              args[0].hasPrefix("/"), args[1] == helperDirectory.appendingPathComponent("agent-runner.js").path,
              args[3] == "capture", args[4] == args[0],
              args[5] == helperDirectory.appendingPathComponent("cli.js").path, args[6] == "watch" else {
            throw ControlError.unavailable("Watcher agent arguments do not match this checkout; cannot verify Node.")
        }
        if isManaged {
            let environment = plist["EnvironmentVariables"] as? [String: String]
            _ = try ManagedRuntime().verify(at: checkout.appendingPathComponent("runtime"))
            let manifestData = try Data(contentsOf: checkout.appendingPathComponent("runtime/manifest.json"))
            let manifestHash = SHA256.hash(data: manifestData).map { String(format: "%02x", $0) }.joined()
            guard args == [checkout.appendingPathComponent("runtime/node").path,
                           helperDirectory.appendingPathComponent("agent-runner.js").path,
                           checkout.appendingPathComponent("helper/data/agent-logs/watcher").path,
                           "capture", checkout.appendingPathComponent("runtime/node").path,
                           helperDirectory.appendingPathComponent("cli.js").path, "watch", "--discovery"],
                  environment == ["HOME": home.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                                  "SNAP_HOME": checkout.appendingPathComponent("helper").path,
                                  "SNAP_RUNTIME_SHA256": manifestHash] else {
                throw ControlError.unavailable("Managed watcher paths do not match the owned installation.")
            }
        }
        guard FileManager.default.isExecutableFile(atPath: args[0]) else {
            throw ControlError.unavailable("The Node executable recorded by the watcher agent is unavailable or not executable.")
        }
        return args[0]
    }
    public func loaded(_ agent: Agent) throws -> Bool {
        guard try runner.run("/bin/launchctl", ["print", domain], timeout: 15) == 0 else {
            throw ControlError.unavailable("The logged-in GUI launchd session is unavailable.")
        }
        let (status, output) = try runner.capture("/bin/launchctl", ["print", "\(domain)/\(agent.rawValue)"], timeout: 15)
        guard status == 0 else { return false }
        let expected = "path = \(plist(agent).path)"
        guard output.split(separator: "\n").contains(where: { $0.trimmingCharacters(in: .whitespaces) == expected }) else {
            throw ControlError.unavailable("Loaded agent does not match the owned agent file; refusing to control it.")
        }
        return true
    }
    public func bootstrap(_ agent: Agent) throws {
        guard try installed(agent) else { throw ControlError.unavailable("Agent not installed. Run install-agent in Terminal.") }
        try verifyExecution()
        guard try runner.run("/bin/launchctl", ["bootstrap", domain, plist(agent).path], timeout: 10) == 0 else {
            throw ControlError.failed("Could not start \(agent.rawValue).")
        }
    }
    public func bootout(_ agent: Agent) throws {
        guard try installed(agent) else { throw ControlError.unavailable("Agent ownership cannot be verified.") }
        // launchd waits for the process to exit (a busy Chrome on a slow Mac can take longer than ten seconds), and
        // killing `launchctl` on a timeout does not cancel the teardown. So a timeout is followed by waiting for the
        // agent to really be gone instead of being reported as a failure.
        let status: Int32?
        do { status = try runner.run("/bin/launchctl", ["bootout", "\(domain)/\(agent.rawValue)"], timeout: Self.bootoutTimeout) }
        catch ControlError.timedOut { status = nil }
        if status == 0 { return }
        if status == nil {
            let deadline = Date().addingTimeInterval(Self.teardownWait)
            repeat {
                if (try? loaded(agent)) == false { return }
                Thread.sleep(forTimeInterval: 0.5)
            } while Date() < deadline
            throw ControlError.timedOut("Stopping \(agent.rawValue) took too long.")
        }
        guard (try? loaded(agent)) == false else { throw ControlError.failed("Could not stop \(agent.rawValue).") }
    }
    static let bootoutTimeout: TimeInterval = 40
    static let teardownWait: TimeInterval = 60
    public func kickstart(_ agent: Agent) throws {
        guard try installed(agent) else { throw ControlError.unavailable("Agent ownership cannot be verified.") }
        try verifyExecution()
        guard try runner.run("/bin/launchctl", ["kickstart", "-k", "\(domain)/\(agent.rawValue)"], timeout: 10) == 0 else {
            throw ControlError.failed("Could not restart \(agent.rawValue).")
        }
    }
}

public struct AgentController {
    public let client: AgentClient
    public let verifyWatcher: () throws -> Void
    public init(client: AgentClient, verifyWatcher: @escaping () throws -> Void) {
        self.client = client
        self.verifyWatcher = verifyWatcher
    }
    private func requireInstalled() throws {
        for agent in Agent.allCases {
            guard try client.installed(agent) else {
                throw ControlError.unavailable("Agents are not installed for this checkout. Run node helper/cli.js install-agent in Terminal.")
            }
        }
    }
    public func start() throws {
        try requireInstalled()
        try client.verifyExecution()
        var watcherStarted = false
        for agent in Agent.allCases {
            if try !client.loaded(agent) {
                try client.bootstrap(agent)
                guard try client.loaded(agent) else { throw ControlError.failed("Agent did not load after starting.") }
                if agent == .watcher { watcherStarted = true }
            }
        }
        if watcherStarted { try verifyWatcher() }
    }
    public func stop() throws {
        try requireInstalled()
        for agent in [Agent.watcher, Agent.chrome] {
            if try client.loaded(agent) {
                try client.bootout(agent)
                guard try !client.loaded(agent) else { throw ControlError.failed("Agent remains loaded after stopping.") }
            }
        }
    }
    public func restart() throws {
        try requireInstalled()
        try client.verifyExecution()
        for agent in Agent.allCases {
            guard try client.loaded(agent) else { throw ControlError.unavailable("Monitoring is stopped. Start it before restarting.") }
        }
        for agent in Agent.allCases {
            try client.kickstart(agent)
            guard try client.loaded(agent) else { throw ControlError.failed("Agent is not loaded after restart.") }
        }
        try verifyWatcher()
    }
    public func restartWatcher() throws {
        guard try client.installed(.watcher), try client.loaded(.watcher) else {
            throw ControlError.unavailable("Watcher agent is not installed and running; start it before applying settings.")
        }
        try client.verifyExecution()
        try client.kickstart(.watcher)
        guard try client.loaded(.watcher) else { throw ControlError.failed("Watcher agent is not loaded after restart.") }
        try verifyWatcher()
    }
}
