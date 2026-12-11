import Foundation
import Darwin
import CryptoKit

public enum MigrationError: LocalizedError {
    case refused(String), failed(String), recovery(String)
    public var errorDescription: String? {
        switch self {
        case .refused(let text), .failed(let text), .recovery(let text): return text
        }
    }
}

public struct MigrationJournal: Codable {
    public let version: Int
    public let source: String
    public let oldHashes: [String: String]
    public let newHashes: [String: String]
    public let oldModes: [String: UInt16]
    public var state: String
}

public struct MigrationService {
    public let home: URL
    public let runner: CommandRunning
    public let captureProcesses: (URL, URL) throws -> [Int32]
    public let verifyStopped: ([Int32]) throws -> Void
    public let verifyStarted: (URL, WatcherSnapshot, Date) throws -> Void
    public let validateConfig: (String, URL, URL) throws -> Void
    public let requireHealthy: (URL) throws -> Void
    let pause: (TimeInterval) -> Void

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser, runner: CommandRunning = ProcessRunner(),
                captureProcesses: @escaping (URL, URL) throws -> [Int32],
                verifyStopped: @escaping ([Int32]) throws -> Void,
                verifyStarted: @escaping (URL, WatcherSnapshot, Date) throws -> Void,
                validateConfig: @escaping (String, URL, URL) throws -> Void,
                requireHealthy: @escaping (URL) throws -> Void,
                pause: @escaping (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }) {
        self.pause = pause
        self.home = home.standardizedFileURL
        self.runner = runner
        self.captureProcesses = captureProcesses
        self.verifyStopped = verifyStopped
        self.verifyStarted = verifyStarted
        self.validateConfig = validateConfig
        self.requireHealthy = requireHealthy
    }
    public var destination: URL { home.appendingPathComponent("Library/Application Support/SnapchatNotify") }
    private var journalURL: URL { destination.appendingPathComponent("migration.json") }
    private var backup: URL { destination.appendingPathComponent("migration-backup") }
    private var data: URL { destination.appendingPathComponent("helper/data") }
    private var config: URL { destination.appendingPathComponent("helper/config.json") }
    private func plist(_ agent: Agent) -> URL { home.appendingPathComponent("Library/LaunchAgents/\(agent.rawValue).plist") }
    private func backupPlist(_ agent: Agent) -> URL { backup.appendingPathComponent("\(agent.rawValue).plist") }
    private func stagedPlist(_ agent: Agent) -> URL { backup.appendingPathComponent("\(agent.rawValue).new.plist") }
    private func client(_ root: URL) -> LaunchctlClient { LaunchctlClient(checkout: root, home: home, runner: runner, pause: pause) }
    private func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    private func regular(_ url: URL) throws -> Data {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attrs[.type] as? FileAttributeType == .typeRegular else { throw MigrationError.refused("A required file is not a regular file.") }
        return try Data(contentsOf: url)
    }
    private func write(_ value: Data, to url: URL, mode: mode_t = 0o600) throws {
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".migration-\(UUID().uuidString)")
        let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode)
        guard fd >= 0 else { throw MigrationError.failed("Could not create a private migration file.") }
        var closed = false
        defer { if !closed { close(fd) }; unlink(tmp.path) }
        try value.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                guard count > 0 else { throw MigrationError.failed("Could not write a migration file.") }
                offset += count
            }
        }
        guard fchmod(fd, mode) == 0, fsync(fd) == 0 else { throw MigrationError.failed("Could not flush a migration file.") }
        close(fd); closed = true
        guard rename(tmp.path, url.path) == 0 else { throw MigrationError.failed("Could not replace an agent file atomically.") }
    }
    private func writeJournal(_ journal: MigrationJournal) throws {
        try write(JSONEncoder().encode(journal), to: journalURL)
    }
    public func journal() throws -> MigrationJournal? {
        guard FileManager.default.fileExists(atPath: journalURL.path) else { return nil }
        let value = try JSONDecoder().decode(MigrationJournal.self, from: regular(journalURL))
        guard value.version == 1, ["pending", "complete", "rolled_back"].contains(value.state),
              URL(fileURLWithPath: value.source).isFileURL, value.source.hasPrefix("/"),
              value.oldHashes.count == 2, value.newHashes.count == 2, value.oldModes.count == 2 else {
            throw MigrationError.recovery("Migration journal is invalid. No agents were changed.")
        }
        return value
    }
    private func agentDefinition(_ old: Data, agent: Agent, source: URL, oldNode: String) throws -> Data {
        guard var object = try PropertyListSerialization.propertyList(from: old, format: nil) as? [String: Any],
              object["Label"] as? String == agent.rawValue,
              var args = object["ProgramArguments"] as? [String],
              var environment = object["EnvironmentVariables"] as? [String: String] else {
            throw MigrationError.refused("Agent definition could not be verified.")
        }
        let runnerPath = source.appendingPathComponent("helper/agent-runner.js").path
        let oldLog = source.appendingPathComponent("helper/data/agent-logs/\(agent == .chrome ? "chrome" : "watcher")").path
        let expected = agent == .watcher
            ? [oldNode, runnerPath, oldLog, "capture", oldNode, source.appendingPathComponent("helper/cli.js").path, "watch", "--discovery"]
            : [oldNode, runnerPath, oldLog, "quiet", "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
               "--remote-debugging-address=127.0.0.1", "--remote-debugging-port=9222",
               "--user-data-dir=\(home.appendingPathComponent("SnapChrome").path)", "https://www.snapchat.com/web"]
        guard args == expected, object["WorkingDirectory"] as? String == source.path,
              object["KeepAlive"] as? Bool == true, object["RunAtLoad"] as? Bool == true,
              (object["ThrottleInterval"] as? NSNumber)?.intValue == 30,
              environment == ["HOME": home.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"] else {
            throw MigrationError.refused("Existing agent arguments or supervision settings differ from the expected installation.")
        }
        let runtime = destination.appendingPathComponent("runtime")
        args[0] = runtime.appendingPathComponent("node").path
        args[1] = runtime.appendingPathComponent("helper/agent-runner.js").path
        args[2] = data.appendingPathComponent("agent-logs/\(agent == .chrome ? "chrome" : "watcher")").path
        if agent == .watcher {
            args[4] = args[0]
            args[5] = runtime.appendingPathComponent("helper/cli.js").path
        }
        environment["SNAP_HOME"] = destination.appendingPathComponent("helper").path
        environment["SNAP_RUNTIME_SHA256"] = hash(try regular(runtime.appendingPathComponent("manifest.json")))
        object["ProgramArguments"] = args
        object["WorkingDirectory"] = runtime.path
        object["EnvironmentVariables"] = environment
        return try PropertyListSerialization.data(fromPropertyList: object, format: .xml, options: 0)
    }
    private let copiedNames = ["events.jsonl", "raw.jsonl", "monitor-state.json", "trigger-state.json", "config.json.bak", "contacts-discovery.json", "contacts-discovery-diagnostic.json",
                               "agent-logs", "agent-logs/chrome.log", "agent-logs/chrome.log.1",
                               "agent-logs/watcher.log", "agent-logs/watcher.log.1"]
    private let ignoredNames = ["agents.json", "history.sqlite", "history.sqlite-wal", "history.sqlite-shm", "history.sqlite-journal",
                                "contacts.sqlite", "contacts.sqlite-wal", "contacts.sqlite-shm", "contacts.sqlite-journal",
                                "watch.lock", "watch.lock.reclaim"]
    private func checkData(from source: URL) throws {
        let directory = source.appendingPathComponent("helper/data").resolvingSymlinksInPath()
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil) else {
            throw MigrationError.refused("Existing data directory could not be read.")
        }
        while let file = enumerator.nextObject() as? URL {
            let canonical = file.resolvingSymlinksInPath().path
            guard canonical.hasPrefix(directory.path + "/") else {
                throw MigrationError.refused("Existing data contains a file outside the data directory.")
            }
            let relative = String(canonical.dropFirst(directory.path.count + 1))
            let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
            let type = attrs[.type] as? FileAttributeType
            guard (copiedNames + ignoredNames).contains(relative), type == .typeDirectory || type == .typeRegular else {
                throw MigrationError.refused("Existing data contains an unsupported file; nothing was changed.")
            }
        }
        _ = try regular(directory.appendingPathComponent("history.sqlite"))
    }
    private func copyData(from source: URL) throws {
        let fm = FileManager.default
        let sourceData = source.appendingPathComponent("helper/data").resolvingSymlinksInPath()
        guard let enumerator = fm.enumerator(at: sourceData, includingPropertiesForKeys: nil, options: []) else {
            throw MigrationError.failed("Existing data directory could not be read.")
        }
        while let file = enumerator.nextObject() as? URL {
            let canonicalPath = file.resolvingSymlinksInPath().path
            guard canonicalPath.hasPrefix(sourceData.path + "/") else {
                throw MigrationError.failed("Existing data contains a file outside the data directory.")
            }
            let relative = String(canonicalPath.dropFirst(sourceData.path.count + 1))
            let top = relative.split(separator: "/").first.map(String.init) ?? ""
            if ignoredNames.contains(top) {
                enumerator.skipDescendants(); continue
            }
            guard copiedNames.contains(relative) else {
                throw MigrationError.failed("Existing data contains an unsupported file; nothing was omitted.")
            }
            let attrs = try fm.attributesOfItem(atPath: file.path)
            let target = data.appendingPathComponent(relative)
            if attrs[.type] as? FileAttributeType == .typeDirectory {
                try fm.createDirectory(at: target, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            } else if attrs[.type] as? FileAttributeType == .typeRegular {
                try fm.copyItem(at: file, to: target)
                try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
            } else { throw MigrationError.failed("Existing data contains a non-regular file; migration was stopped.") }
        }
        try HistoryBackup().copy(from: sourceData.appendingPathComponent("history.sqlite"),
                                 to: data.appendingPathComponent("history.sqlite"))
        let contacts = sourceData.appendingPathComponent("contacts.sqlite")
        if fm.fileExists(atPath: contacts.path) {
            try HistoryBackup().copy(from: contacts, to: data.appendingPathComponent("contacts.sqlite"),
                                     tables: ["contacts", "observations", "event_labels"])
        } else if ["-wal", "-shm", "-journal"].contains(where: { fm.fileExists(atPath: contacts.path + $0) }) {
            throw MigrationError.failed("Contact database sidecars exist without their database; nothing was omitted.")
        }
    }

    public func migrate(source: URL, bundled: URL) throws {
        let source = source.standardizedFileURL
        let fm = FileManager.default
        guard source != destination.standardizedFileURL, !fm.fileExists(atPath: destination.path) else {
            throw MigrationError.refused("A managed installation or interrupted migration already exists. Recover it before retrying.")
        }
        let oldClient = client(source)
        for agent in Agent.allCases {
            guard try oldClient.installed(agent), try oldClient.loaded(agent) else {
                throw MigrationError.refused("Both owned agents must be installed and loaded before migration.")
            }
        }
        let node = try oldClient.nodePath()
        try requireHealthy(source)
        let oldConfig = try regular(source.appendingPathComponent("helper/config.json"))
        try validateConfig(node, oldClient.helperDirectory, source.appendingPathComponent("helper/config.json"))
        try checkData(from: source)
        let runtimeManifest = try ManagedRuntime().verify(at: bundled)
        let support = destination.deletingLastPathComponent()
        let space = try fm.attributesOfFileSystem(forPath: support.path)[.systemFreeSize] as? NSNumber
        let size = try fm.allocatedSizeOfDirectory(at: source.appendingPathComponent("helper/data"))
            + fm.allocatedSizeOfDirectory(at: bundled)
        guard let space, space.uint64Value > UInt64(max(0, size)) * 2 + 100_000_000 else {
            throw MigrationError.refused("Insufficient available space or free space could not be checked.")
        }
        guard mkdir(destination.path, 0o700) == 0 else { throw MigrationError.refused("Cannot create the managed installation directory.") }
        try fm.createDirectory(at: backup, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try fm.createDirectory(at: destination.appendingPathComponent("helper"), withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o700])
        try fm.createDirectory(at: data, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try ManagedRuntime().install(from: bundled, to: destination.appendingPathComponent("runtime"))
        guard try ManagedRuntime().verify(at: destination.appendingPathComponent("runtime")).bundle == runtimeManifest.bundle else {
            throw MigrationError.refused("Copied runtime does not match the bundle.")
        }
        try write(oldConfig, to: backup.appendingPathComponent("config.json"))
        var oldHashes: [String: String] = [:]
        var newHashes: [String: String] = [:]
        var oldModes: [String: UInt16] = [:]
        var entries: [[String: String]] = []
        for agent in Agent.allCases {
            guard try oldClient.installed(agent) else { throw MigrationError.refused("Agent ownership changed before backup.") }
            let old = try regular(plist(agent))
            guard let mode = try fm.attributesOfItem(atPath: plist(agent).path)[.posixPermissions] as? NSNumber else {
                throw MigrationError.refused("Agent permissions cannot be verified.")
            }
            let new = try agentDefinition(old, agent: agent, source: source, oldNode: node)
            oldHashes[agent.rawValue] = hash(old)
            newHashes[agent.rawValue] = hash(new)
            oldModes[agent.rawValue] = UInt16(mode.intValue & 0o777)
            try write(old, to: backupPlist(agent))
            try write(new, to: stagedPlist(agent))
            entries.append(["label": agent.rawValue, "file": plist(agent).path, "hash": hash(new)])
        }
        let manifest = try JSONSerialization.data(withJSONObject: ["version": 1, "items": entries], options: .prettyPrinted)
        try write(manifest, to: data.appendingPathComponent("agents.json"))
        var journal = MigrationJournal(version: 1, source: source.path, oldHashes: oldHashes, newHashes: newHashes, oldModes: oldModes, state: "pending")
        try writeJournal(journal)
        var phase = "checking agents"
        do {
            for agent in Agent.allCases {
                guard try oldClient.installed(agent), try oldClient.loaded(agent),
                      hash(try regular(plist(agent))) == oldHashes[agent.rawValue] else {
                    throw MigrationError.failed("Agent ownership changed before the switch.")
                }
            }
            let processes = try captureProcesses(source, destination)
            phase = "stopping agents"
            try AgentController(client: oldClient, verifyWatcher: {}).stop()
            try verifyStopped(processes)
            guard try regular(source.appendingPathComponent("helper/config.json")) == oldConfig else {
                throw MigrationError.failed("Configuration changed during migration.")
            }
            phase = "copying data"
            try write(oldConfig, to: config)
            try copyData(from: source)
            phase = "validating the copied configuration"
            try validateConfig(destination.appendingPathComponent("runtime/node").path,
                               destination.appendingPathComponent("runtime/helper"), config)
            phase = "replacing agent files"
            for agent in Agent.allCases {
                guard hash(try regular(plist(agent))) == oldHashes[agent.rawValue] else {
                    throw MigrationError.failed("An agent file changed during migration.")
                }
                try write(try regular(stagedPlist(agent)), to: plist(agent), mode: mode_t(oldModes[agent.rawValue]!))
            }
            let managed = client(destination)
            let previous = WatcherSnapshot(checkout: destination)
            let started = Date()
            phase = "starting the managed agents"
            try AgentController(client: managed, verifyWatcher: {
                try verifyStarted(destination, previous, started)
            }).start()
            phase = "verifying monitoring recovery"
            try requireHealthy(destination)
            journal.state = "complete"
            try writeJournal(journal)
        } catch {
            let reason = safeReason(error)
            do { try recover() }
            catch { throw MigrationError.recovery("Migration failed while \(phase) (\(reason)) and automatic recovery did not finish (\(safeReason(error))). Use Recover migration before using controls; the original checkout and backups remain.") }
            throw MigrationError.failed("Migration failed while \(phase) (\(reason)). The original agents were restored; managed files and backups were retained.")
        }
    }

    public func recover() throws {
        guard var journal = try journal() else {
            throw MigrationError.recovery("There is no interrupted migration to recover.")
        }
        if journal.state == "rolled_back" { return }
        guard journal.state == "pending" else { throw MigrationError.recovery("A completed migration cannot be rolled back automatically.") }
        let source = URL(fileURLWithPath: journal.source, isDirectory: true).standardizedFileURL
        let old = client(source)
        let managed = client(destination)
        for agent in Agent.allCases {
            let previous = try regular(backupPlist(agent))
            let current = try regular(plist(agent))
            guard hash(previous) == journal.oldHashes[agent.rawValue],
                  hash(current) == journal.oldHashes[agent.rawValue] || hash(current) == journal.newHashes[agent.rawValue] else {
                throw MigrationError.recovery("An agent or backup changed; automatic recovery refused to overwrite it.")
            }
        }
        let processes = try captureProcesses(source, destination)
        for agent in [Agent.watcher, Agent.chrome] {
            let current = hash(try regular(plist(agent)))
            let owner = current == journal.oldHashes[agent.rawValue] ? old : managed
            guard try owner.installed(agent) else { throw MigrationError.recovery("Agent ownership could not be verified during recovery.") }
            if try owner.loaded(agent) { try owner.bootout(agent) }
            guard try !owner.loaded(agent) else { throw MigrationError.recovery("An agent remains loaded during recovery.") }
        }
        try verifyStopped(processes)
        for agent in Agent.allCases {
            guard let mode = journal.oldModes[agent.rawValue], mode <= 0o777 else {
                throw MigrationError.recovery("Original agent permissions are invalid.")
            }
            try write(try regular(backupPlist(agent)), to: plist(agent), mode: mode_t(mode))
        }
        let originalNode = try old.nodePath()
        try validateConfig(originalNode, old.helperDirectory, source.appendingPathComponent("helper/config.json"))
        let previous = WatcherSnapshot(checkout: source)
        let started = Date()
        try AgentController(client: old, verifyWatcher: {
            try verifyStarted(source, previous, started)
        }).start()
        try requireHealthy(source)
        try HistoryBackup().cleanupSnapshot(in: data)
        journal.state = "rolled_back"
        try writeJournal(journal)
    }
}

private func safeReason(_ error: Error) -> String {
    if let error = error as? MigrationError { return error.localizedDescription }
    if let error = error as? ControlError { return error.localizedDescription }
    if let error = error as? RuntimeError { return error.localizedDescription }
    if let error = error as? HistoryBackupError { return error.localizedDescription }
    if let error = error as? ValidationFailure { return error.localizedDescription }
    return "a local file or command operation failed"
}

private extension FileManager {
    func allocatedSizeOfDirectory(at directory: URL) throws -> Int64 {
        guard let contents = enumerator(at: directory, includingPropertiesForKeys: [.fileSizeKey]) else {
            throw MigrationError.refused("Cannot inspect the existing files for migration.")
        }
        var size: Int64 = 0
        while let file = contents.nextObject() as? URL {
            let attrs = try attributesOfItem(atPath: file.path)
            guard let type = attrs[.type] as? FileAttributeType, type == .typeRegular || type == .typeDirectory else {
                throw MigrationError.refused("Migration source contains a non-regular file.")
            }
            if type == .typeRegular { size += (attrs[.size] as? NSNumber)?.int64Value ?? 0 }
        }
        return size
    }
}
