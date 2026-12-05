import Foundation
import Darwin
import CryptoKit

public struct ProfileSwitchJournal: Codable {
    public let version: Int
    public let id: String
    public let oldChromeHash: String
    public let newChromeHash: String
    public let watcherHash: String
    public let oldOwnershipHash: String
    public let newOwnershipHash: String
    public let chromeMode: UInt16
    public var state: String
}

public struct ProfileSwitchService {
    public let home: URL
    public let runner: CommandRunning
    public let captureProcesses: (URL, URL) throws -> [Int32]
    public let verifyStopped: ([Int32]) throws -> Void
    public let verifyStarted: (URL, WatcherSnapshot, Date) throws -> Void
    public let requireHealthy: (URL) throws -> Void
    public let requireSetupReady: (URL) throws -> Void
    public let verifyActiveChrome: (LaunchctlClient) throws -> Void
    let checkpoint: (String) throws -> Void

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser, runner: CommandRunning = ProcessRunner(),
                captureProcesses: @escaping (URL, URL) throws -> [Int32],
                verifyStopped: @escaping ([Int32]) throws -> Void,
                verifyStarted: @escaping (URL, WatcherSnapshot, Date) throws -> Void,
                requireHealthy: @escaping (URL) throws -> Void,
                requireSetupReady: ((URL) throws -> Void)? = nil,
                verifyActiveChrome: @escaping (LaunchctlClient) throws -> Void = { try LoopbackBrowser(client: $0).checkDedicatedProfile() },
                checkpoint: @escaping (String) throws -> Void = { _ in }) {
        self.home = home.standardizedFileURL
        self.runner = runner
        self.captureProcesses = captureProcesses
        self.verifyStopped = verifyStopped
        self.verifyStarted = verifyStarted
        self.requireHealthy = requireHealthy
        self.requireSetupReady = requireSetupReady ?? requireHealthy
        self.verifyActiveChrome = verifyActiveChrome
        self.checkpoint = checkpoint
    }

    public var root: URL { home.appendingPathComponent("Library/Application Support/SnapchatNotify") }
    private var profile: URL { root.appendingPathComponent("chrome-profile") }
    private var journalFile: URL { root.appendingPathComponent("profile-switch.json") }
    private var ownership: URL { root.appendingPathComponent("helper/data/agents.json") }
    private func stage(_ id: String) -> URL { root.appendingPathComponent(".profile-switch-\(id)") }
    private func plist(_ agent: Agent) -> URL { home.appendingPathComponent("Library/LaunchAgents/\(agent.rawValue).plist") }
    private func client() -> LaunchctlClient { LaunchctlClient(checkout: root, home: home, runner: runner) }
    private func digest(_ value: Data) -> String { SHA256.hash(data: value).map { String(format: "%02x", $0) }.joined() }

    private func read(_ url: URL) throws -> Data {
        var metadata = stat()
        guard lstat(url.path, &metadata) == 0, (metadata.st_mode & S_IFMT) == S_IFREG else {
            throw MigrationError.refused("A profile switch file is missing or not regular.")
        }
        return try Data(contentsOf: url)
    }

    private func write(_ value: Data, to url: URL, mode: mode_t = 0o600) throws {
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".profile-write-\(UUID().uuidString)")
        let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode)
        guard fd >= 0 else { throw MigrationError.failed("Could not create a private profile switch file.") }
        var closed = false
        defer { if !closed { close(fd) }; unlink(temporary.path) }
        try value.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                guard count > 0 else { throw MigrationError.failed("Could not write a profile switch file.") }
                offset += count
            }
        }
        guard fchmod(fd, mode) == 0, fsync(fd) == 0 else { throw MigrationError.failed("Could not flush a profile switch file.") }
        close(fd); closed = true
        guard rename(temporary.path, url.path) == 0 else { throw MigrationError.failed("Could not replace a profile switch file.") }
    }

    private func locked<T>(_ action: () throws -> T) throws -> T {
        let lock = root.appendingPathComponent(".runtime-update.lock")
        let fd = open(lock.path, O_RDWR | O_CREAT | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw MigrationError.refused("The installation lock is unavailable.") }
        defer { close(fd) }
        var metadata = stat()
        guard fstat(fd, &metadata) == 0, (metadata.st_mode & S_IFMT) == S_IFREG,
              flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            throw MigrationError.refused("Another update or profile switch is in progress.")
        }
        defer { flock(fd, LOCK_UN) }
        return try action()
    }

    public func journal() throws -> ProfileSwitchJournal? {
        var metadata = stat()
        guard lstat(journalFile.path, &metadata) == 0 else {
            if errno == ENOENT { return nil }
            throw MigrationError.recovery("The profile switch journal is inaccessible.")
        }
        let journal = try JSONDecoder().decode(ProfileSwitchJournal.self, from: read(journalFile))
        let validHash: (String) -> Bool = { $0.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil }
        guard journal.version == 1, UUID(uuidString: journal.id)?.uuidString == journal.id,
              ["pending", "awaiting_sign_in", "complete", "rolled_back"].contains(journal.state),
              [journal.oldChromeHash, journal.newChromeHash, journal.watcherHash,
               journal.oldOwnershipHash, journal.newOwnershipHash].allSatisfy(validHash),
              journal.chromeMode <= 0o777 else {
            throw MigrationError.recovery("The profile switch journal is invalid.")
        }
        return journal
    }

    private func save(_ journal: ProfileSwitchJournal) throws {
        try write(JSONEncoder().encode(journal), to: journalFile)
    }

    public func switchProfile() throws {
        try locked {
            guard try journal() == nil,
                  try LiveMigrationChecks(home: home, runner: runner).service().journal()?.state != "pending",
                  try LiveMigrationChecks(home: home, runner: runner).runtimeUpdateService().journal()?.state != "pending" else {
                throw MigrationError.refused("An earlier installation operation needs review.")
            }
            let owner = client()
            for agent in Agent.allCases {
                guard try owner.installed(agent), try owner.loaded(agent) else {
                    throw MigrationError.refused("Both owned managed agents must be running.")
                }
            }
            guard try owner.chromeProfilePath() == home.appendingPathComponent("SnapChrome").path else {
                throw MigrationError.refused("The existing Chrome profile is not the expected legacy profile.")
            }
            var metadata = stat()
            guard lstat(profile.path, &metadata) != 0, errno == ENOENT else {
                throw MigrationError.refused("The new Chrome profile path already exists or cannot be inspected.")
            }
            try requireHealthy(root)
            let oldChrome = try read(plist(.chrome))
            let watcher = try read(plist(.watcher))
            let oldOwnership = try read(ownership)
            guard var object = try PropertyListSerialization.propertyList(from: oldChrome, format: nil) as? [String: Any],
                  var args = object["ProgramArguments"] as? [String], args.count == 9,
                  let mode = try FileManager.default.attributesOfItem(atPath: plist(.chrome).path)[.posixPermissions] as? NSNumber else {
                throw MigrationError.refused("The owned Chrome agent could not be verified.")
            }
            args[7] = "--user-data-dir=\(profile.path)"
            args.insert(contentsOf: ManagedChromeArguments.firstRunFlags, at: 8)
            object["ProgramArguments"] = args
            let newChrome = try PropertyListSerialization.data(fromPropertyList: object, format: .xml, options: 0)
            guard var manifest = try JSONSerialization.jsonObject(with: oldOwnership) as? [String: Any],
                  var entries = manifest["items"] as? [[String: String]], entries.count == 2,
                  let index = entries.firstIndex(where: { $0["label"] == Agent.chrome.rawValue }),
                  entries[index]["hash"] == digest(oldChrome) else {
                throw MigrationError.refused("The ownership manifest could not be verified.")
            }
            entries[index]["hash"] = digest(newChrome)
            manifest["items"] = entries
            let newOwnership = try JSONSerialization.data(withJSONObject: manifest, options: .prettyPrinted)
            let id = UUID().uuidString
            let work = stage(id)
            guard mkdir(work.path, 0o700) == 0 else { throw MigrationError.failed("Could not create profile switch backup.") }
            for (name, value) in [("chrome.old", oldChrome), ("chrome.new", newChrome),
                                  ("ownership.old", oldOwnership), ("ownership.new", newOwnership)] {
                try write(value, to: work.appendingPathComponent(name))
            }
            var record = ProfileSwitchJournal(version: 1, id: id, oldChromeHash: digest(oldChrome),
                newChromeHash: digest(newChrome), watcherHash: digest(watcher), oldOwnershipHash: digest(oldOwnership),
                newOwnershipHash: digest(newOwnership), chromeMode: UInt16(mode.intValue & 0o777), state: "pending")
            try save(record)
            do {
                guard try owner.installed(.chrome), try owner.installed(.watcher),
                      digest(try read(plist(.chrome))) == record.oldChromeHash,
                      digest(try read(plist(.watcher))) == record.watcherHash,
                      digest(try read(ownership)) == record.oldOwnershipHash else {
                    throw MigrationError.failed("Agent ownership changed before switching profiles.")
                }
                let processes = try captureProcesses(root, root)
                try AgentController(client: owner, verifyWatcher: {}).stop()
                try verifyStopped(processes)
                try checkpoint("stopped")
                guard mkdir(profile.path, 0o700) == 0 else { throw MigrationError.failed("Could not create the new private profile.") }
                guard digest(try read(plist(.chrome))) == record.oldChromeHash,
                      digest(try read(ownership)) == record.oldOwnershipHash else {
                    throw MigrationError.failed("Agent ownership changed during the switch.")
                }
                try write(newChrome, to: plist(.chrome), mode: mode_t(record.chromeMode))
                try checkpoint("chrome")
                guard digest(try read(plist(.chrome))) == record.newChromeHash,
                      digest(try read(plist(.watcher))) == record.watcherHash,
                      digest(try read(ownership)) == record.oldOwnershipHash else {
                    throw MigrationError.failed("Agent ownership changed during the switch.")
                }
                try write(newOwnership, to: ownership)
                try checkpoint("ownership")
                let previous = WatcherSnapshot(checkout: root)
                let started = Date()
                try AgentController(client: owner, verifyWatcher: { try verifyStarted(root, previous, started) }).start()
                try verifyActiveChrome(owner)
                try checkpoint("started")
                record.state = "awaiting_sign_in"
                try save(record)
            } catch {
                do { try recoverLocked() }
                catch { throw MigrationError.recovery("Profile switch failed and automatic recovery did not finish. Recover the profile switch before continuing; files were retained.") }
                throw MigrationError.failed("Profile switch failed. The previous agents were restored; both profiles and backups were retained.")
            }
        }
    }

    public func completeAfterSignIn() throws {
        try locked {
            guard var record = try journal(), record.state == "awaiting_sign_in",
                  try client().chromeProfilePath() == profile.path else {
                throw MigrationError.refused("There is no profile switch awaiting sign-in.")
            }
            try requireSetupReady(root)
            record.state = "complete"
            try save(record)
        }
    }

    public func recover() throws { try locked { try recoverLocked() } }

    private func recoverLocked() throws {
        guard var record = try journal(), ["pending", "awaiting_sign_in"].contains(record.state) else {
            throw MigrationError.recovery("There is no profile switch to recover.")
        }
        let work = stage(record.id)
        let oldChrome = try read(work.appendingPathComponent("chrome.old"))
        let newChrome = try read(work.appendingPathComponent("chrome.new"))
        let oldOwnership = try read(work.appendingPathComponent("ownership.old"))
        let newOwnership = try read(work.appendingPathComponent("ownership.new"))
        let currentChrome = digest(try read(plist(.chrome)))
        let currentOwnership = digest(try read(ownership))
        guard digest(oldChrome) == record.oldChromeHash, digest(newChrome) == record.newChromeHash,
              digest(oldOwnership) == record.oldOwnershipHash, digest(newOwnership) == record.newOwnershipHash,
              [record.oldChromeHash, record.newChromeHash].contains(currentChrome),
              [record.oldOwnershipHash, record.newOwnershipHash].contains(currentOwnership),
              digest(try read(plist(.watcher))) == record.watcherHash else {
            throw MigrationError.recovery("An agent or backup changed; recovery refused to overwrite it.")
        }
        let processes = try captureProcesses(root, root)
        let owner = client()
        for agent in Agent.allCases { _ = try owner.loaded(agent) }
        try write(currentChrome == record.oldChromeHash ? oldOwnership : newOwnership, to: ownership)
        try AgentController(client: owner, verifyWatcher: {}).stop()
        try verifyStopped(processes)
        guard digest(try read(plist(.chrome))) == currentChrome,
              digest(try read(plist(.watcher))) == record.watcherHash else {
            throw MigrationError.recovery("An agent changed while recovery was stopping it.")
        }
        try write(oldChrome, to: plist(.chrome), mode: mode_t(record.chromeMode))
        try write(oldOwnership, to: ownership)
        let previous = WatcherSnapshot(checkout: root)
        let started = Date()
        try AgentController(client: owner, verifyWatcher: { try verifyStarted(root, previous, started) }).start()
        try requireHealthy(root)
        record.state = "rolled_back"
        try save(record)
    }
}
