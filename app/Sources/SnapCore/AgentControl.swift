import Foundation
import Darwin
import CryptoKit

public enum ControlError: LocalizedError {
    case unavailable(String), failed(String), timedOut(String)
    /// launchd did not do what `launchctl` asked. `code` is launchctl's last exit status (0 means it said yes but the
    /// agent stayed loaded) and `tries` how many times it was asked. Neither contains paths or names.
    case launchd(operation: String, code: Int32, tries: Int)
    public var errorDescription: String? {
        switch self {
        case .unavailable(let message), .failed(let message), .timedOut(let message): return message
        case .launchd(let operation, let code, let tries):
            return code == 0
                ? "launchd accepted the request to \(operation) an agent, but it stayed loaded (\(tries) tries)."
                : "launchd refused to \(operation) an agent (launchctl exit code \(code), \(tries) tries)."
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
        case .launchd: return "launchd_refused"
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
    /// Waits between retries; tests replace it so they do not really sleep.
    public let pause: (TimeInterval) -> Void
    public init(checkout: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser,
                uid: UInt32 = getuid(), runner: CommandRunning = ProcessRunner(),
                pause: @escaping (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }) {
        self.checkout = checkout.standardizedFileURL
        self.home = home.standardizedFileURL
        self.uid = uid
        self.runner = runner
        self.pause = pause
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
    public func loaded(_ agent: Agent) throws -> Bool { try snapshot(agent).isLoaded }

    /// What `launchctl print` reports about one owned agent. `state` is empty and `pid` 0 when launchd did not say.
    public struct AgentSnapshot: Equatable {
        public let isLoaded: Bool
        public let state: String
        public let pid: Int32
        static let notLoaded = AgentSnapshot(isLoaded: false, state: "", pid: 0)
    }

    public func snapshot(_ agent: Agent) throws -> AgentSnapshot {
        // Right after login or a restart the GUI domain can briefly refuse to answer, so ask a few times.
        var domainReady = false
        for attempt in 0..<Self.domainChecks {
            if attempt > 0 { pause(1) }
            if try runner.run("/bin/launchctl", ["print", domain], timeout: 15) == 0 { domainReady = true; break }
        }
        guard domainReady else { throw ControlError.unavailable("The logged-in GUI launchd session is unavailable.") }
        let (status, output) = try runner.capture("/bin/launchctl", ["print", "\(domain)/\(agent.rawValue)"], timeout: 15)
        guard status == 0 else { return .notLoaded }
        let lines = output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        guard lines.contains("path = \(plist(agent).path)") else {
            throw ControlError.unavailable("Loaded agent does not match the owned agent file; refusing to control it.")
        }
        var state = ""
        var pid: Int32 = 0
        for line in lines {
            if state.isEmpty, line.hasPrefix("state = ") { state = String(line.dropFirst(8)) }
            if pid == 0, line.hasPrefix("pid = "), let value = Int32(line.dropFirst(6)) { pid = value }
        }
        return AgentSnapshot(isLoaded: true, state: state, pid: pid)
    }
    static let domainChecks = 3
    static let transitionalStates = ["spawn", "not running", "exit", "waiting", "starting"]

    /// Waits until both agents have been running, with unchanged process ids, for `window` seconds, so an update does
    /// not start while the app or launchd is still starting or restarting them. Returns false if that does not happen
    /// within `timeout` seconds. Only clearly transitional states (such as "spawn scheduled") count as unsettled; a launchd that reports nothing recognisable counts as settled.
    public func agentsAreStable(window: TimeInterval = 6, timeout: TimeInterval = 30, interval: TimeInterval = 1) -> Bool {
        let needed = max(1, Int((window / interval).rounded(.up)))
        let limit = max(needed + 1, Int((timeout / interval).rounded(.up)))
        var previous: [Int32] = []
        var streak = 0
        for poll in 0..<limit {
            if poll > 0 { pause(interval) }
            var pids: [Int32] = []
            var running = true
            for agent in Agent.allCases {
                guard let snap = try? snapshot(agent), snap.isLoaded else { running = false; break }
                // Only states that clearly mean "in transition" hold the update back, so an unexpected word never blocks it.
                if Self.transitionalStates.contains(where: { snap.state.lowercased().contains($0) }) { running = false; break }
                pids.append(snap.pid)
            }
            if running && (streak == 0 || pids == previous) { streak += 1 } else { streak = running ? 1 : 0 }
            previous = pids
            if streak > needed { return true }
        }
        return false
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
        // launchd can answer "no" (for example exit code 5) while the agent is still starting up or already shutting
        // down, and killing `launchctl` after a timeout does not cancel a teardown that is under way. So the exit code
        // is never trusted on its own: after each try the real state is read with `launchctl print`, an agent that is
        // gone counts as stopped, and a refusal is retried a few times with a growing pause.
        var code: Int32 = 0
        for attempt in 0..<Self.bootoutAttempts {
            if attempt > 0 { pause(Self.bootoutBackoff * Double(1 << (attempt - 1))) }
            var timedOut = false
            do { code = try runner.run("/bin/launchctl", ["bootout", "\(domain)/\(agent.rawValue)"], timeout: Self.bootoutTimeout) }
            catch ControlError.timedOut { timedOut = true }
            if !timedOut && code == 0 { return }
            if waitUntilGone(agent, limit: timedOut ? Self.teardownWait : 0) { return }
            if timedOut { throw ControlError.timedOut("Stopping \(agent.rawValue) took too long.") }
        }
        throw ControlError.launchd(operation: "stop", code: code, tries: Self.bootoutAttempts)
    }
    private func waitUntilGone(_ agent: Agent, limit: TimeInterval) -> Bool {
        var waited: TimeInterval = 0
        while true {
            if (try? loaded(agent)) == false { return true }
            if waited >= limit { return false }
            pause(0.5)
            waited += 0.5
        }
    }
    static let bootoutTimeout: TimeInterval = 40
    static let teardownWait: TimeInterval = 60
    static let bootoutAttempts = 4
    static let bootoutBackoff: TimeInterval = 1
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
    let pause: (TimeInterval) -> Void
    public init(client: AgentClient, verifyWatcher: @escaping () throws -> Void,
                pause: @escaping (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }) {
        self.client = client
        self.verifyWatcher = verifyWatcher
        self.pause = pause
    }
    static let settleChecks = 40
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
                // launchd can still list an agent for a moment after it said yes (it is shutting down).
                var checks = 0
                while try client.loaded(agent) {
                    checks += 1
                    if checks > Self.settleChecks { throw ControlError.launchd(operation: "stop", code: 0, tries: 1) }
                    pause(0.5)
                }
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
