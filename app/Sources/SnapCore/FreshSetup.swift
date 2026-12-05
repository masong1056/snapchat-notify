import Foundation
import Darwin
import CryptoKit

public struct FreshSetupJournal: Codable {
    public let version: Int
    public var state: String
}

public struct FreshSetupService {
    private static let defaultConfig = Data(#"{"targets":[],"trigger":{"enabled":false,"dryRun":false}}"#.utf8)
    public let home: URL
    public let runner: CommandRunning
    public let captureProcesses: (URL, URL) throws -> [Int32]
    public let verifyStopped: ([Int32]) throws -> Void
    public let verifyStarted: (URL, WatcherSnapshot, Date) throws -> Void
    public let validateConfig: (String, URL, URL) throws -> Void
    public let requireHealthy: (URL) throws -> Void
    public let chromeAvailable: () -> Bool
    public let verifyActiveChrome: (LaunchctlClient) throws -> Void
    let checkpoint: (String) throws -> Void

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser, runner: CommandRunning = ProcessRunner(),
                captureProcesses: @escaping (URL, URL) throws -> [Int32],
                verifyStopped: @escaping ([Int32]) throws -> Void,
                verifyStarted: @escaping (URL, WatcherSnapshot, Date) throws -> Void,
                validateConfig: @escaping (String, URL, URL) throws -> Void,
                requireHealthy: @escaping (URL) throws -> Void,
                chromeAvailable: @escaping () -> Bool = {
                    FileManager.default.isExecutableFile(atPath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
                }, verifyActiveChrome: @escaping (LaunchctlClient) throws -> Void = { try LoopbackBrowser(client: $0).checkDedicatedProfile() },
                checkpoint: @escaping (String) throws -> Void = { _ in }) {
        self.home = home.standardizedFileURL
        self.runner = runner
        self.captureProcesses = captureProcesses
        self.verifyStopped = verifyStopped
        self.verifyStarted = verifyStarted
        self.validateConfig = validateConfig
        self.requireHealthy = requireHealthy
        self.chromeAvailable = chromeAvailable
        self.verifyActiveChrome = verifyActiveChrome
        self.checkpoint = checkpoint
    }

    public var root: URL { home.appendingPathComponent("Library/Application Support/SnapchatNotify") }
    private var data: URL { root.appendingPathComponent("helper/data") }
    private var runtime: URL { root.appendingPathComponent("runtime") }
    private var journalFile: URL { root.appendingPathComponent("fresh-setup.json") }
    private func plist(_ agent: Agent) -> URL { home.appendingPathComponent("Library/LaunchAgents/\(agent.rawValue).plist") }
    private func client() -> LaunchctlClient { LaunchctlClient(checkout: root, home: home, runner: runner) }
    private func hash(_ value: Data) -> String { SHA256.hash(data: value).map { String(format: "%02x", $0) }.joined() }

    private func item(_ url: URL) throws -> mode_t? {
        var metadata = stat()
        if lstat(url.path, &metadata) == 0 { return metadata.st_mode & S_IFMT }
        guard errno == ENOENT else { throw MigrationError.refused("A setup path cannot be inspected.") }
        return nil
    }

    private func read(_ url: URL) throws -> Data {
        guard try item(url) == S_IFREG else { throw MigrationError.refused("A setup file is missing or not regular.") }
        return try Data(contentsOf: url)
    }

    private func create(_ value: Data, at url: URL) throws {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw MigrationError.failed("Could not create a private setup file.") }
        defer { close(fd) }
        try value.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                guard count > 0 else { throw MigrationError.failed("Could not write a private setup file.") }
                offset += count
            }
        }
        guard fchmod(fd, 0o600) == 0, fsync(fd) == 0 else { throw MigrationError.failed("Could not flush a setup file.") }
    }

    private func save(_ journal: FreshSetupJournal) throws {
        let temporary = root.appendingPathComponent(".setup-write-\(UUID().uuidString)")
        try create(JSONEncoder().encode(journal), at: temporary)
        defer { unlink(temporary.path) }
        guard rename(temporary.path, journalFile.path) == 0 else { throw MigrationError.failed("Could not update setup state.") }
    }

    public func journal() throws -> FreshSetupJournal? {
        guard try item(journalFile) != nil else { return nil }
        let journal = try JSONDecoder().decode(FreshSetupJournal.self, from: read(journalFile))
        guard journal.version == 1, ["pending", "awaiting_sign_in", "complete"].contains(journal.state) else {
            throw MigrationError.recovery("The setup journal is invalid.")
        }
        return journal
    }

    private func locked<T>(_ action: () throws -> T) throws -> T {
        let fd = open(root.appendingPathComponent(".runtime-update.lock").path, O_RDWR | O_CREAT | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw MigrationError.refused("The installation lock is unavailable.") }
        defer { close(fd) }
        var metadata = stat()
        guard fstat(fd, &metadata) == 0, (metadata.st_mode & S_IFMT) == S_IFREG,
              flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw MigrationError.refused("Another installation operation is in progress.") }
        defer { flock(fd, LOCK_UN) }
        return try action()
    }

    private func definition(_ agent: Agent, runtimeHash: String) throws -> Data {
        let node = runtime.appendingPathComponent("node").path
        let helper = runtime.appendingPathComponent("helper")
        let runner = helper.appendingPathComponent("agent-runner.js").path
        let log = data.appendingPathComponent("agent-logs/\(agent == .chrome ? "chrome" : "watcher")").path
        let args = agent == .chrome
            ? [node, runner, log, "quiet", "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
               "--remote-debugging-address=127.0.0.1", "--remote-debugging-port=9222",
               "--user-data-dir=\(root.appendingPathComponent("chrome-profile").path)"] +
               ManagedChromeArguments.firstRunFlags + ["https://www.snapchat.com/web"]
            : [node, runner, log, "capture", node, helper.appendingPathComponent("cli.js").path, "watch", "--discovery"]
        let object: [String: Any] = [
            "Label": agent.rawValue, "ProgramArguments": args, "WorkingDirectory": runtime.path,
            "EnvironmentVariables": ["HOME": home.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                                     "SNAP_HOME": root.appendingPathComponent("helper").path, "SNAP_RUNTIME_SHA256": runtimeHash],
            "RunAtLoad": true, "KeepAlive": true, "ThrottleInterval": 30,
            "StandardOutPath": "/dev/null", "StandardErrorPath": "/dev/null"
        ]
        return try PropertyListSerialization.data(fromPropertyList: object, format: .xml, options: 0)
    }

    public func provision(bundled: URL, savedPath: String?, managedAdoptionApplied: Bool) throws {
        guard InstallationInspector(home: home, savedPath: savedPath, managedAdoptionApplied: managedAdoptionApplied).inspect() == .fresh else {
            throw MigrationError.refused("An existing or uncertain setup was found; nothing was created.")
        }
        guard chromeAvailable() else { throw MigrationError.refused("Install Google Chrome before setting up monitoring.") }
        _ = try ManagedRuntime().verify(at: bundled)
        let support = root.deletingLastPathComponent()
        guard try item(support) == S_IFDIR else { throw MigrationError.refused("Application Support is unavailable or not a directory.") }
        let launchAgents = plist(.chrome).deletingLastPathComponent()
        if let type = try item(launchAgents) {
            guard type == S_IFDIR else { throw MigrationError.refused("LaunchAgents is not a directory.") }
        }
        for agent in Agent.allCases {
            guard try item(plist(agent)) == nil, try !client().loaded(agent) else {
                throw MigrationError.refused("A Snapchat Notify agent already exists; nothing was created.")
            }
        }
        let processes = try captureProcesses(root, root)
        guard processes.isEmpty else { throw MigrationError.refused("The debugging port is already in use.") }
        try verifyStopped(processes)
        guard mkdir(root.path, 0o700) == 0 else { throw MigrationError.refused("Could not exclusively create the installation directory.") }
        try create(JSONEncoder().encode(FreshSetupJournal(version: 1, state: "pending")), at: journalFile)
        try checkpoint("journal")
        guard mkdir(root.appendingPathComponent("helper").path, 0o700) == 0,
              mkdir(data.path, 0o700) == 0,
              mkdir(root.appendingPathComponent("chrome-profile").path, 0o700) == 0 else {
            throw MigrationError.failed("Could not create private setup directories; review the incomplete setup.")
        }
        try ManagedRuntime().install(from: bundled, to: runtime)
        let config = root.appendingPathComponent("helper/config.json")
        try create(Self.defaultConfig, at: config)
        try validateConfig(runtime.appendingPathComponent("node").path, runtime.appendingPathComponent("helper"), config)
        let runtimeHash = hash(try read(runtime.appendingPathComponent("manifest.json")))
        let definitions = try Agent.allCases.map { ($0, try definition($0, runtimeHash: runtimeHash)) }
        let entries = definitions.map { ["label": $0.0.rawValue, "file": plist($0.0).path, "hash": hash($0.1)] }
        let manifest = try JSONSerialization.data(withJSONObject: ["version": 1, "items": entries], options: .prettyPrinted)
        let backup = root.appendingPathComponent("setup-backup")
        guard mkdir(backup.path, 0o700) == 0 else { throw MigrationError.failed("Could not create setup backup.") }
        for (agent, content) in definitions { try create(content, at: backup.appendingPathComponent(agent.rawValue)) }
        try create(manifest, at: backup.appendingPathComponent("agents.json"))
        try create(manifest, at: data.appendingPathComponent("agents.json"))
        if try item(launchAgents) == nil {
            guard mkdir(launchAgents.path, 0o700) == 0 else { throw MigrationError.failed("Could not create the LaunchAgents directory.") }
        }
        for (agent, content) in definitions {
            guard try !client().loaded(agent) else { throw MigrationError.refused("An agent label became active during setup.") }
            try create(content, at: plist(agent))
            try checkpoint("agent-\(agent.rawValue)")
        }
        try checkpoint("agents")
        try resume()
    }

    public func resume() throws {
        try locked { try resumeLocked() }
    }

    private func resumeLocked() throws {
        guard var record = try journal(), record.state == "pending" else {
            throw MigrationError.recovery("There is no incomplete setup to resume.")
        }
        guard chromeAvailable() else { throw MigrationError.refused("Install Google Chrome before resuming setup.") }
        guard try item(root.appendingPathComponent("chrome-profile")) == S_IFDIR,
              try item(root.appendingPathComponent("helper")) == S_IFDIR,
              try item(data) == S_IFDIR else { throw MigrationError.recovery("Setup is incomplete; no files were replaced.") }
        let runtimeManifest = try ManagedRuntime().verify(at: runtime)
        let rootNames = Set(try FileManager.default.contentsOfDirectory(atPath: root.path))
        guard rootNames.isSubset(of: Set(["fresh-setup.json", "helper", "runtime", "chrome-profile", "setup-backup", ".runtime-update.lock"])) else {
            throw MigrationError.recovery("Setup contains unknown files; no files were replaced.")
        }
        let helperNames = Set(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("helper").path))
        guard helperNames.isSubset(of: Set(["config.json", "data"])) else {
            throw MigrationError.recovery("Setup contains unknown helper files; no files were replaced.")
        }
        let runtimeNames = Set(try FileManager.default.contentsOfDirectory(atPath: runtime.path))
        let allowedRuntime = Set(runtimeManifest.files.keys.filter { !$0.contains("/") } + ["manifest.json", "helper"])
        let runtimeHelperNames = Set(try FileManager.default.contentsOfDirectory(atPath: runtime.appendingPathComponent("helper").path))
        let allowedRuntimeHelper = Set(runtimeManifest.files.keys.filter { $0.hasPrefix("helper/") }.map { String($0.dropFirst(7)) })
        guard runtimeNames == allowedRuntime, runtimeHelperNames == allowedRuntimeHelper else {
            throw MigrationError.recovery("Setup runtime contains unknown or missing files.")
        }
        let allowedData: Set<String> = ["agents.json", "events.jsonl", "raw.jsonl", "monitor-state.json",
            "trigger-state.json", "config.json.bak", "contacts-discovery.json", "contacts-discovery-diagnostic.json",
            "agent-logs", "history.sqlite", "history.sqlite-wal", "history.sqlite-shm", "history.sqlite-journal",
            "contacts.sqlite", "contacts.sqlite-wal", "contacts.sqlite-shm", "contacts.sqlite-journal", "watch.lock", "watch.lock.reclaim"]
        guard Set(try FileManager.default.contentsOfDirectory(atPath: data.path)).isSubset(of: allowedData) else {
            throw MigrationError.recovery("Setup data contains unknown files; no files were replaced.")
        }
        for name in try FileManager.default.contentsOfDirectory(atPath: data.path) {
            let file = data.appendingPathComponent(name)
            if name == "agent-logs" {
                guard try item(file) == S_IFDIR else { throw MigrationError.recovery("Setup logs are not a directory.") }
                for log in try FileManager.default.contentsOfDirectory(atPath: file.path) {
                    guard ["chrome.log", "chrome.log.1", "watcher.log", "watcher.log.1"].contains(log),
                          try item(file.appendingPathComponent(log)) == S_IFREG else {
                        throw MigrationError.recovery("Setup logs contain unknown files.")
                    }
                }
            } else {
                guard try item(file) == S_IFREG else { throw MigrationError.recovery("Setup data contains a non-regular file.") }
            }
        }
        let config = try read(root.appendingPathComponent("helper/config.json"))
        guard config == Self.defaultConfig || config == Data(#"{"targets":[]}"#.utf8) else {
            throw MigrationError.recovery("Setup configuration changed; no files were replaced.")
        }
        try validateConfig(runtime.appendingPathComponent("node").path, runtime.appendingPathComponent("helper"),
                           root.appendingPathComponent("helper/config.json"))
        let runtimeHash = hash(try read(runtime.appendingPathComponent("manifest.json")))
        let owner = client()
        let backup = root.appendingPathComponent("setup-backup")
        guard try item(backup) == S_IFDIR,
              Set(try FileManager.default.contentsOfDirectory(atPath: backup.path)) == Set(Agent.allCases.map(\.rawValue) + ["agents.json"]),
              let manifest = try JSONSerialization.jsonObject(with: read(backup.appendingPathComponent("agents.json"))) as? [String: Any],
              (manifest["version"] as? NSNumber)?.intValue == 1,
              let entries = manifest["items"] as? [[String: String]], entries.count == 2,
              Set(entries.compactMap { $0["label"] }) == Set(Agent.allCases.map(\.rawValue)) else {
            throw MigrationError.recovery("Setup ownership backup is incomplete or changed.")
        }
        let savedOwnership = try read(backup.appendingPathComponent("agents.json"))
        let ownershipFile = data.appendingPathComponent("agents.json")
        if try item(ownershipFile) != nil {
            guard try read(ownershipFile) == savedOwnership else {
                throw MigrationError.recovery("Setup ownership changed; no files were replaced.")
            }
        }
        var missing: [(Agent, Data)] = []
        for agent in Agent.allCases {
            let saved = try read(backup.appendingPathComponent(agent.rawValue))
            guard let entry = entries.first(where: { $0["label"] == agent.rawValue }),
                  Set(entry.keys) == Set(["label", "file", "hash"]), entry["file"] == plist(agent).path,
                  entry["hash"] == hash(saved) else { throw MigrationError.recovery("Setup ownership backup changed.") }
            let actual = try PropertyListSerialization.propertyList(from: saved, format: nil) as? NSDictionary
            let expected = try PropertyListSerialization.propertyList(from: definition(agent, runtimeHash: runtimeHash), format: nil) as? NSDictionary
            guard let actual, let expected, actual.isEqual(expected) else {
                throw MigrationError.recovery("An owned setup agent changed; no files were replaced.")
            }
            if try item(plist(agent)) == nil {
                guard try !owner.loaded(agent) else { throw MigrationError.recovery("A missing setup agent is already loaded.") }
                missing.append((agent, saved))
            } else {
                guard try read(plist(agent)) == saved else {
                    throw MigrationError.recovery("An existing setup agent changed; no files were replaced.")
                }
                _ = try owner.loaded(agent)
            }
        }
        let launchAgents = plist(.chrome).deletingLastPathComponent()
        if try item(launchAgents) == nil {
            guard mkdir(launchAgents.path, 0o700) == 0 else { throw MigrationError.recovery("Could not create LaunchAgents directory.") }
        } else if try item(launchAgents) != S_IFDIR {
            throw MigrationError.recovery("LaunchAgents is not a directory.")
        }
        if try item(ownershipFile) == nil { try create(savedOwnership, at: ownershipFile) }
        for (agent, saved) in missing { try create(saved, at: plist(agent)) }
        for agent in Agent.allCases {
            guard try owner.installed(agent) else { throw MigrationError.recovery("Setup agent ownership could not be verified.") }
        }
        guard try owner.chromeProfilePath() == root.appendingPathComponent("chrome-profile").path else {
            throw MigrationError.recovery("The setup profile does not match the owned agent.")
        }
        let chromeLoaded = try owner.loaded(.chrome)
        let watcherLoaded = try owner.loaded(.watcher)
        if chromeLoaded {
            try verifyActiveChrome(owner)
        } else {
            guard !watcherLoaded else { throw MigrationError.recovery("The watcher is loaded without its Chrome agent; review setup.") }
            let processes = try captureProcesses(root, root)
            guard processes.isEmpty else { throw MigrationError.recovery("The debugging port is already in use.") }
            try verifyStopped(processes)
        }
        let previous = WatcherSnapshot(checkout: root)
        let started = Date()
        try AgentController(client: owner, verifyWatcher: { try verifyStarted(root, previous, started) }).start()
        try verifyActiveChrome(owner)
        record.state = "awaiting_sign_in"
        try save(record)
    }

    public func completeAfterSignIn() throws {
        try locked { try completeLocked() }
    }

    private func completeLocked() throws {
        guard var record = try journal(), record.state == "awaiting_sign_in",
              try client().chromeProfilePath() == root.appendingPathComponent("chrome-profile").path else {
            throw MigrationError.refused("There is no setup awaiting sign-in.")
        }
        try requireHealthy(root)
        record.state = "complete"
        try save(record)
    }
}
