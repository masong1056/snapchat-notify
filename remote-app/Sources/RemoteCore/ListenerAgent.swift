import Foundation

/// Where the Remote app keeps its files.
public struct RemotePaths: Sendable {
    public let home: URL
    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) { self.home = home }
    public var support: URL { home.appendingPathComponent("Library/Application Support/SnapchatNotifyRemote") }
    public var logs: URL { home.appendingPathComponent("Library/Logs/SnapchatNotifyRemote") }
    public var launchAgents: URL { home.appendingPathComponent("Library/LaunchAgents") }
    public var agentPlist: URL { launchAgents.appendingPathComponent("\(ListenerAgent.label).plist") }
    public var stateFile: URL { support.appendingPathComponent("state.json") }
    public var activityFile: URL { support.appendingPathComponent("activity.jsonl") }
}

/// The part of launchctl this app uses, so tests can use a stand-in.
public protocol LaunchControl: Sendable {
    func isLoaded(label: String) throws -> Bool
    func bootstrap(plist: URL) throws
    func bootout(label: String) throws
}

public struct SystemLaunchControl: LaunchControl {
    public init() {}
    private var domain: String { "gui/\(getuid())" }

    private func run(_ arguments: [String]) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { throw RemoteError.message("Could not start launchctl.") }
        process.waitUntilExit()
        return process.terminationStatus
    }

    public func isLoaded(label: String) throws -> Bool { try run(["print", "\(domain)/\(label)"]) == 0 }

    public func bootstrap(plist: URL) throws {
        guard try run(["bootstrap", domain, plist.path]) == 0 else {
            throw RemoteError.message("macOS would not start the background listener. Sign in to macOS normally and try again.")
        }
    }

    public func bootout(label: String) throws {
        guard try run(["bootout", "\(domain)/\(label)"]) == 0 else {
            throw RemoteError.message("macOS would not stop the background listener.")
        }
    }
}

/// The per-user background listener: a launchd agent that runs the bundled Go core's `listen` command.
public struct ListenerAgent: Sendable {
    public static let label = "com.snapchat-notify.remote-client"

    public enum Installation: Equatable, Sendable {
        case missing
        case current      // ours, pointing at this app's listener
        case stale        // ours, but pointing somewhere else (the app was moved or replaced)
        case foreign      // a file with this name that this app did not write
    }

    public let binary: URL
    public let paths: RemotePaths
    public let control: LaunchControl

    public init(binary: URL, paths: RemotePaths = RemotePaths(), control: LaunchControl = SystemLaunchControl()) {
        self.binary = binary; self.paths = paths; self.control = control
    }

    public func definition() -> [String: Any] {
        [
            "Label": Self.label,
            "ProgramArguments": [binary.path, "--dir", paths.support.path, "listen", "--json"],
            "RunAtLoad": true,
            "KeepAlive": true,
            "ThrottleInterval": 10,
            "ProcessType": "Background",
            "StandardOutPath": paths.logs.appendingPathComponent("listener.log").path,
            "StandardErrorPath": paths.logs.appendingPathComponent("listener.log").path,
            "EnvironmentVariables": ["HOME": paths.home.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"],
        ]
    }

    func serialized() throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: definition(), format: .xml, options: 0)
    }

    public func installation() -> Installation {
        guard let data = try? Data(contentsOf: paths.agentPlist) else { return .missing }
        guard data.count < 65_536, let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              plist["Label"] as? String == Self.label,
              let arguments = plist["ProgramArguments"] as? [String], arguments.count >= 5,
              arguments[0].hasSuffix("/snapchat-notify-remote"), arguments.last == "--json" else { return .foreign }
        return data == (try? serialized()) ? .current : .stale
    }

    public func isRunning() -> Bool { (try? control.isLoaded(label: Self.label)) ?? false }

    /// Turns "listen in the background" on. A file that is not ours is never overwritten.
    public func install() throws {
        switch installation() {
        case .foreign: throw RemoteError.message("A different file already uses this background item's name, so it was left alone.")
        case .current: if !isRunning() { try control.bootstrap(plist: paths.agentPlist) }
        case .stale, .missing:
            if installation() == .stale, isRunning() { try control.bootout(label: Self.label) }
            let fm = FileManager.default
            try fm.createDirectory(at: paths.launchAgents, withIntermediateDirectories: true)
            try fm.createDirectory(at: paths.logs, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try fm.createDirectory(at: paths.support, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let temporary = paths.agentPlist.appendingPathExtension("tmp")
            try serialized().write(to: temporary, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: temporary.path)
            _ = try fm.replaceItemAt(paths.agentPlist, withItemAt: temporary)
            try control.bootstrap(plist: paths.agentPlist)
        }
    }

    /// Turns it off: stops the listener and removes the plist, but only if this app wrote it.
    public func uninstall() throws {
        switch installation() {
        case .foreign: throw RemoteError.message("A different file uses this background item's name, so it was left alone.")
        case .missing:
            if isRunning() { try control.bootout(label: Self.label) }
        case .current, .stale:
            if isRunning() { try control.bootout(label: Self.label) }
            try FileManager.default.removeItem(at: paths.agentPlist)
        }
    }

    /// Called at launch: if the background item is ours but points at an old location (the app moved or updated),
    /// rewrite and reload it. Does nothing when it is missing (the person turned it off) or not ours.
    public func repairIfStale() throws {
        guard installation() == .stale else { return }
        try install()
    }
}

public enum ShortcutCatalog {
    /// Names from `shortcuts list`, one per line, shortened and cleaned. Empty when the tool is unavailable.
    public static func parse(_ data: Data) -> [String] {
        var names: [String] = []
        for line in String(decoding: data.prefix(262_144), as: UTF8.self).split(separator: "\n") {
            let name = line.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, name.utf16.count <= 200,
                  !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { continue }
            names.append(name)
            if names.count == 500 { break }
        }
        return names
    }

    public static func load() async -> [String] {
        guard let output = try? await ProcessRunner.run(executable: "/usr/bin/shortcuts", arguments: ["list"],
                                                        environment: ["PATH": "/usr/bin:/bin"], timeout: 15),
              output.status == 0 else { return [] }
        return parse(output.stdout)
    }
}
