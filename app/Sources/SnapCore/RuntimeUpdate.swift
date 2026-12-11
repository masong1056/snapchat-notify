import Foundation
import Darwin
import CryptoKit

public struct RuntimeUpdatePreview {
    public let oldNode: String
    public let newNode: String
    public let oldBundle: String
    public let newBundle: String
    public let changedFiles: [String]
    public let originalSchema: Int
    public let targetSchema: Int
    public let originalContactsSchema: Int?
    public let targetContactsSchema: Int?
    fileprivate let oldRuntimeHash: String
    fileprivate let newRuntimeHash: String
}

public struct RuntimeUpdateJournal: Codable {
    public let version: Int
    public let id: String
    public let oldRuntimeHash: String
    public let newRuntimeHash: String
    public let oldAgentHashes: [String: String]
    public let newAgentHashes: [String: String]
    public let oldAgentModes: [String: UInt16]
    public let oldOwnershipHash: String
    public let newOwnershipHash: String
    public let targetSchema: Int
    public var originalSchema: Int?
    public var historyHash: String?
    public var originalContactsSchema: Int? = nil
    public var contactsHash: String? = nil
    public var state: String
}

public struct RuntimeUpdateService {
    public let home: URL
    public let runner: CommandRunning
    public let captureProcesses: (URL, URL) throws -> [Int32]
    public let verifyStopped: ([Int32]) throws -> Void
    public let verifyStarted: (URL, WatcherSnapshot, Date) throws -> Void
    public let validateConfig: (String, URL, URL) throws -> Void
    public let requireHealthy: (URL) throws -> Void
    let checkpoint: (String) throws -> Void
    /// Receives the real stages of an update (for the "Finalizing update" screen). It does nothing unless a
    /// handler is set, and it never changes what the update does.
    public let progress: UpdateProgressReporter
    let pause: (TimeInterval) -> Void

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser, runner: CommandRunning = ProcessRunner(),
                captureProcesses: @escaping (URL, URL) throws -> [Int32],
                verifyStopped: @escaping ([Int32]) throws -> Void,
                verifyStarted: @escaping (URL, WatcherSnapshot, Date) throws -> Void,
                validateConfig: @escaping (String, URL, URL) throws -> Void,
                requireHealthy: @escaping (URL) throws -> Void,
                checkpoint: @escaping (String) throws -> Void = { _ in },
                progress: UpdateProgressReporter = UpdateProgressReporter(),
                pause: @escaping (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }) {
        self.pause = pause
        self.home = home.standardizedFileURL
        self.runner = runner
        self.captureProcesses = captureProcesses
        self.verifyStopped = verifyStopped
        self.verifyStarted = verifyStarted
        self.validateConfig = validateConfig
        self.requireHealthy = requireHealthy
        self.checkpoint = checkpoint
        self.progress = progress
    }

    public var root: URL { home.appendingPathComponent("Library/Application Support/SnapchatNotify") }
    private var runtime: URL { root.appendingPathComponent("runtime") }
    private var data: URL { root.appendingPathComponent("helper/data") }
    private var journalFile: URL { root.appendingPathComponent("runtime-update.json") }
    private var ownership: URL { data.appendingPathComponent("agents.json") }
    private var history: URL { data.appendingPathComponent("history.sqlite") }
    private var contactsDatabase: URL { data.appendingPathComponent("contacts.sqlite") }
    private func stage(_ id: String) -> URL { root.appendingPathComponent(".runtime-update-\(id)") }
    private func plist(_ agent: Agent) -> URL { home.appendingPathComponent("Library/LaunchAgents/\(agent.rawValue).plist") }
    private func client() -> LaunchctlClient { LaunchctlClient(checkout: root, home: home, runner: runner, pause: pause) }
    /// True once both agents have been running, unchanged, for a few seconds (see `LaunchctlClient.agentsAreStable`).
    public func agentsAreStable() -> Bool { client().agentsAreStable() }
    private func digest(_ value: Data) -> String { SHA256.hash(data: value).map { String(format: "%02x", $0) }.joined() }
    private func digestFile(_ url: URL) throws -> String {
        var metadata = stat()
        guard lstat(url.path, &metadata) == 0, (metadata.st_mode & S_IFMT) == S_IFREG else {
            throw MigrationError.refused("A required runtime-update file is unavailable or not regular.")
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let chunk = try file.read(upToCount: 1024 * 1024), !chunk.isEmpty { hash.update(data: chunk) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
    private func read(_ url: URL) throws -> Data {
        var metadata = stat()
        guard lstat(url.path, &metadata) == 0, (metadata.st_mode & S_IFMT) == S_IFREG else {
            throw MigrationError.refused("A required runtime-update file is unavailable or not regular.")
        }
        return try Data(contentsOf: url)
    }
    private func write(_ value: Data, to url: URL, mode: mode_t = 0o600) throws {
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".update-\(UUID().uuidString)")
        let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode)
        guard fd >= 0 else { throw MigrationError.failed("Update file create failed (POSIX code \(errno)).") }
        var closed = false
        defer { if !closed { close(fd) }; unlink(temporary.path) }
        try value.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                guard count > 0 else { throw MigrationError.failed("Update file write failed (POSIX code \(errno)).") }
                offset += count
            }
        }
        guard fchmod(fd, mode) == 0, fsync(fd) == 0 else {
            throw MigrationError.failed("Update file flush failed (POSIX code \(errno)).")
        }
        close(fd); closed = true
        guard rename(temporary.path, url.path) == 0 else {
            throw MigrationError.failed("Update file replace failed (POSIX code \(errno)).")
        }
    }
    private func save(_ journal: RuntimeUpdateJournal) throws {
        try write(JSONEncoder().encode(journal), to: journalFile)
    }
    private func locked<T>(_ body: () throws -> T) throws -> T {
        let lock = root.appendingPathComponent(".runtime-update.lock")
        let fd = open(lock.path, O_RDWR | O_CREAT | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw MigrationError.refused("The runtime update lock is unavailable.") }
        defer { close(fd) }
        var metadata = stat()
        guard fstat(fd, &metadata) == 0, (metadata.st_mode & S_IFMT) == S_IFREG,
              flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            throw MigrationError.refused("Another runtime update or recovery may be in progress.")
        }
        defer { flock(fd, LOCK_UN) }
        return try body()
    }
    public func journal() throws -> RuntimeUpdateJournal? {
        guard FileManager.default.fileExists(atPath: journalFile.path) else { return nil }
        let value = try JSONDecoder().decode(RuntimeUpdateJournal.self, from: read(journalFile))
        let validHash: (String) -> Bool = { $0.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil }
        guard value.version == 1, UUID(uuidString: value.id)?.uuidString == value.id,
              ["pending", "complete", "rolled_back"].contains(value.state),
              validHash(value.oldRuntimeHash), validHash(value.newRuntimeHash),
              validHash(value.oldOwnershipHash), validHash(value.newOwnershipHash),
              Set(value.oldAgentHashes.keys) == Set(Agent.allCases.map(\.rawValue)),
              Set(value.newAgentHashes.keys) == Set(Agent.allCases.map(\.rawValue)),
              Set(value.oldAgentModes.keys) == Set(Agent.allCases.map(\.rawValue)),
              value.oldAgentHashes.values.allSatisfy(validHash), value.newAgentHashes.values.allSatisfy(validHash),
              value.oldAgentModes.values.allSatisfy({ $0 <= 0o777 }), value.targetSchema >= 0,
              (value.originalSchema == nil && value.historyHash == nil) ||
                (value.originalSchema != nil && value.originalSchema! >= 0 && value.historyHash.map(validHash) == true),
              (value.originalContactsSchema == nil && value.contactsHash == nil) ||
                (value.originalContactsSchema != nil && value.originalContactsSchema! >= 0 && value.contactsHash.map(validHash) == true) else {
            throw MigrationError.recovery("Runtime update journal is invalid. No agents were changed.")
        }
        return value
    }

    public func preview(bundled: URL) throws -> RuntimeUpdatePreview {
        if try journal()?.state == "pending" {
            throw MigrationError.refused("Recover the interrupted runtime update before continuing.")
        }
        if let state = try LiveMigrationChecks(home: home, runner: runner).profileSwitchService().journal()?.state,
           ["pending", "awaiting_sign_in"].contains(state) {
            throw MigrationError.refused("Finish or recover the profile switch before updating the runtime.")
        }
        if let state = try LiveMigrationChecks(home: home, runner: runner).freshSetupService().journal()?.state,
           ["pending", "awaiting_sign_in"].contains(state) {
            throw MigrationError.refused("Finish the first setup before updating the runtime.")
        }
        let owner = client()
        for agent in Agent.allCases {
            guard try owner.installed(agent), try owner.loaded(agent) else {
                throw MigrationError.refused("Both owned managed agents must be installed and running.")
            }
        }
        try owner.verifyExecution()
        let current = try ManagedRuntime().verify(at: runtime)
        let next = try ManagedRuntime().verify(at: bundled)
        guard let schema = next.historySchema, schema >= 0 else {
            throw MigrationError.refused("The bundled runtime does not declare its history schema.")
        }
        guard next.contactsSchema.map({ $0 >= 0 }) ?? true else {
            throw MigrationError.refused("The bundled contacts schema is invalid.")
        }
        let files = Set(current.files.keys).union(next.files.keys).filter { current.files[$0] != next.files[$0] }.sorted()
        let oldHash = digest(try read(runtime.appendingPathComponent("manifest.json")))
        let newHash = digest(try read(bundled.appendingPathComponent("manifest.json")))
        guard oldHash != newHash else { throw MigrationError.refused("The managed runtime already matches the bundled runtime.") }
        let currentSchema = Int(try HistoryBackup().schemaVersionOfLiveDatabase(history))
        let currentContactsSchema = FileManager.default.fileExists(atPath: contactsDatabase.path)
            ? Int(try HistoryBackup().schemaVersionOfLiveDatabase(contactsDatabase)) : nil
        if let currentContactsSchema {
            guard let nextSchema = next.contactsSchema, nextSchema >= currentContactsSchema else {
                throw MigrationError.refused("The bundled runtime does not support the installed contacts schema.")
            }
        }
        return RuntimeUpdatePreview(oldNode: current.nodeVersion, newNode: next.nodeVersion,
            oldBundle: current.bundle, newBundle: next.bundle, changedFiles: files, originalSchema: currentSchema,
            targetSchema: schema, originalContactsSchema: currentContactsSchema, targetContactsSchema: next.contactsSchema,
            oldRuntimeHash: oldHash, newRuntimeHash: newHash)
    }

    public func update(bundled: URL, approved: RuntimeUpdatePreview) throws {
        try locked { try updateLocked(bundled: bundled, approved: approved) }
    }

    /// The same health gate `update` applies first, as a yes/no question for the automatic update.
    public func isHealthy() -> Bool {
        do { try requireHealthy(root); return true }
        catch let error as ControlError where error.isChromeUpdatedWhileRunning { return true }
        catch { return false }
    }

    private func updateLocked(bundled: URL, approved: RuntimeUpdatePreview) throws {
        progress.report(.checking, 0.2)
        let preview = try preview(bundled: bundled)
        guard preview.oldRuntimeHash == approved.oldRuntimeHash, preview.newRuntimeHash == approved.newRuntimeHash,
              preview.originalSchema == approved.originalSchema, preview.targetSchema == approved.targetSchema else {
            throw MigrationError.refused("The runtime or history schema changed since the preview; review the update again.")
        }
        guard preview.originalContactsSchema == approved.originalContactsSchema,
              preview.targetContactsSchema == approved.targetContactsSchema else {
            throw MigrationError.refused("The contacts schema changed since the preview; review the update again.")
        }
        // A Chrome that updated itself on disk while running still has the right profile and port. The update
        // restarts Chrome, and the check after the restart is strict, so only this one early gate tolerates it.
        do { try requireHealthy(root) }
        catch let error as ControlError where error.isChromeUpdatedWhileRunning {}
        progress.report(.checking, 0.8)
        let oldConfig = try read(root.appendingPathComponent("helper/config.json"))
        try validateConfig(try client().nodePath(), client().helperDirectory, root.appendingPathComponent("helper/config.json"))
        let fm = FileManager.default
        let id = UUID().uuidString
        let work = stage(id)
        guard mkdir(work.path, 0o700) == 0 else { throw MigrationError.failed("Could not create a private update backup.") }
        progress.report(.checking, 1)
        progress.report(.preparing, 0)
        try ManagedRuntime().install(from: bundled, to: work.appendingPathComponent("runtime"),
                                     progress: { progress.report(.preparing, $0 * 0.9) })
        let oldRuntimeHash = digest(try read(runtime.appendingPathComponent("manifest.json")))
        let newRuntimeHash = digest(try read(work.appendingPathComponent("runtime/manifest.json")))
        guard oldRuntimeHash != newRuntimeHash else { throw MigrationError.refused("The managed runtime already matches the bundled runtime.") }
        let oldOwnership = try read(ownership)
        try write(oldOwnership, to: work.appendingPathComponent("agents.old.json"))
        var oldHashes: [String: String] = [:]
        var newHashes: [String: String] = [:]
        var modes: [String: UInt16] = [:]
        var entries: [[String: String]] = []
        progress.report(.preparing, 0.92)
        for agent in Agent.allCases {
            guard try client().installed(agent) else { throw MigrationError.refused("Agent ownership changed before backup.") }
            let old = try read(plist(agent))
            guard var object = try PropertyListSerialization.propertyList(from: old, format: nil) as? [String: Any],
                  var environment = object["EnvironmentVariables"] as? [String: String],
                  environment["SNAP_RUNTIME_SHA256"] == oldRuntimeHash,
                  let mode = try fm.attributesOfItem(atPath: plist(agent).path)[.posixPermissions] as? NSNumber else {
                throw MigrationError.refused("The owned agent definition could not be verified.")
            }
            environment["SNAP_RUNTIME_SHA256"] = newRuntimeHash
            object["EnvironmentVariables"] = environment
            let new = try PropertyListSerialization.data(fromPropertyList: object, format: .xml, options: 0)
            oldHashes[agent.rawValue] = digest(old)
            newHashes[agent.rawValue] = digest(new)
            modes[agent.rawValue] = UInt16(mode.intValue & 0o777)
            try write(old, to: work.appendingPathComponent("\(agent.rawValue).old.plist"))
            try write(new, to: work.appendingPathComponent("\(agent.rawValue).new.plist"))
            entries.append(["label": agent.rawValue, "file": plist(agent).path, "hash": digest(new)])
        }
        let newOwnership = try JSONSerialization.data(withJSONObject: ["version": 1, "items": entries], options: .prettyPrinted)
        try write(newOwnership, to: work.appendingPathComponent("agents.new.json"))
        var journal = RuntimeUpdateJournal(version: 1, id: id, oldRuntimeHash: oldRuntimeHash, newRuntimeHash: newRuntimeHash,
            oldAgentHashes: oldHashes, newAgentHashes: newHashes, oldAgentModes: modes,
            oldOwnershipHash: digest(oldOwnership), newOwnershipHash: digest(newOwnership),
            targetSchema: preview.targetSchema, originalSchema: nil, historyHash: nil, state: "pending")
        try save(journal)
        progress.report(.preparing, 1)
        var phase = "checking ownership"
        do {
            for agent in Agent.allCases {
                guard try client().installed(agent), try client().loaded(agent),
                      digest(try read(plist(agent))) == oldHashes[agent.rawValue] else {
                    throw MigrationError.failed("Agent ownership changed before the update.")
                }
            }
            let previous = WatcherSnapshot(checkout: root)
            let processes = try captureProcesses(root, root)
            phase = "stopping agents"
            progress.report(.stopping, 0)
            try AgentController(client: client(), verifyWatcher: {}, pause: pause).stop()
            progress.report(.stopping, 0.5)
            try verifyStopped(processes)
            progress.report(.stopping, 1)
            try checkpoint("stopped")
            guard try read(root.appendingPathComponent("helper/config.json")) == oldConfig else {
                throw MigrationError.failed("Configuration changed during the update.")
            }
            phase = "backing up history"
            progress.report(.backingUp, 0)
            // The two databases share this stage in proportion to their real sizes.
            func size(_ url: URL) -> Double {
                ((try? fm.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.doubleValue ?? 0
            }
            let historySize = size(history)
            let contactsSize = size(contactsDatabase)
            let historyShare = historySize / max(historySize + contactsSize, 1)
            let backup = work.appendingPathComponent("history.sqlite")
            try HistoryBackup().copy(from: history, to: backup)
            progress.report(.backingUp, contactsSize > 0 ? historyShare : 1)
            journal.originalSchema = Int(try HistoryBackup().schemaVersion(ofPrivateCopy: backup))
            guard journal.originalSchema == preview.originalSchema else {
                throw MigrationError.failed("The history schema changed after the preview.")
            }
            journal.historyHash = try digestFile(backup)
            let contactsExist = fm.fileExists(atPath: contactsDatabase.path)
            guard contactsExist == (preview.originalContactsSchema != nil) else {
                throw MigrationError.failed("The contact database changed after the preview.")
            }
            if contactsExist {
                let contactsBackup = work.appendingPathComponent("contacts.sqlite")
                try HistoryBackup().copy(from: contactsDatabase, to: contactsBackup,
                                         tables: ["contacts", "observations", "event_labels"])
                journal.originalContactsSchema = Int(try HistoryBackup().schemaVersion(ofPrivateCopy: contactsBackup))
                guard journal.originalContactsSchema == preview.originalContactsSchema else {
                    throw MigrationError.failed("The contacts schema changed after the preview.")
                }
                journal.contactsHash = try digestFile(contactsBackup)
            }
            try save(journal)
            progress.report(.backingUp, 1)
            try checkpoint("history")
            phase = "swapping runtime"
            progress.report(.swapping, 0)
            _ = try ManagedRuntime().verify(at: runtime)
            _ = try ManagedRuntime().verify(at: work.appendingPathComponent("runtime"))
            guard digest(try read(runtime.appendingPathComponent("manifest.json"))) == oldRuntimeHash,
                  digest(try read(work.appendingPathComponent("runtime/manifest.json"))) == newRuntimeHash else {
                throw MigrationError.failed("Runtime files changed during the update.")
            }
            guard renamex_np(runtime.path, work.appendingPathComponent("runtime").path, UInt32(RENAME_SWAP)) == 0 else {
                throw MigrationError.failed("Runtime swap failed (POSIX code \(errno)).")
            }
            try checkpoint("swapped")
            progress.report(.swapping, 0.4)
            for agent in Agent.allCases {
                guard digest(try read(plist(agent))) == oldHashes[agent.rawValue] else {
                    throw MigrationError.failed("An agent file changed during the update.")
                }
                try write(try read(work.appendingPathComponent("\(agent.rawValue).new.plist")),
                          to: plist(agent), mode: mode_t(modes[agent.rawValue]!))
                try checkpoint("plist-\(agent.rawValue)")
                progress.report(.swapping, 0.4 + 0.5 / Double(Agent.allCases.count) * Double((Agent.allCases.firstIndex(of: agent) ?? 0) + 1))
            }
            guard digest(try read(ownership)) == journal.oldOwnershipHash else {
                throw MigrationError.failed("Agent ownership changed during the update.")
            }
            try write(newOwnership, to: ownership)
            try checkpoint("ownership")
            progress.report(.swapping, 1)
            phase = "validating configuration"
            try validateConfig(try client().nodePath(), client().helperDirectory, root.appendingPathComponent("helper/config.json"))
            let started = Date()
            phase = "starting agents"
            progress.report(.starting, 0.1)
            try AgentController(client: client(), verifyWatcher: {
                progress.report(.starting, 0.5)
                try verifyStarted(root, previous, started)
            }).start()
            progress.report(.starting, 1)
            try checkpoint("started")
            phase = "verifying monitoring"
            progress.report(.verifying, 0)
            try requireHealthy(root)
            progress.report(.verifying, 0.8)
            guard Int(try HistoryBackup().schemaVersionOfLiveDatabase(history)) == preview.targetSchema else {
                throw MigrationError.failed("The updated history schema does not match the reviewed version.")
            }
            if fm.fileExists(atPath: contactsDatabase.path) {
                guard let targetSchema = preview.targetContactsSchema,
                      Int(try HistoryBackup().schemaVersionOfLiveDatabase(contactsDatabase)) == targetSchema else {
                    throw MigrationError.failed("The updated contacts schema does not match the reviewed version.")
                }
            } else if preview.originalContactsSchema != nil {
                throw MigrationError.failed("The updated contacts database is unavailable.")
            }
            progress.report(.verifying, 0.95)
            try checkpoint("healthy")
            journal.state = "complete"
            try save(journal)
            progress.report(.verifying, 1)
        } catch {
            let reason = updateReason(error)
            let category = UpdateFailureDetail.category(of: error)
            progress.recordFailure(UpdateFailureDetail(stage: phase, category: category))
            progress.note("Something went wrong; restoring the previous helper")
            do { try recoverWithRetries() }
            catch {
                progress.recordFailure(UpdateFailureDetail(stage: phase, category: category,
                                                           recovery: UpdateFailureDetail.category(of: error)))
                throw MigrationError.recovery("Runtime update failed while \(phase) (\(reason)); automatic recovery did not finish (\(updateReason(error))). Use Recover runtime update; backups were retained.")
            }
            throw MigrationError.failed("Runtime update failed while \(phase) (\(reason)). The previous runtime and agents were restored; backups were retained.")
        }
    }

    /// A slow shutdown (a busy Chrome on a slow Mac) can make the first restore attempt fail even though the same
    /// step succeeds a few seconds later. Recovery is safe to repeat, so transient failures get a few more tries.
    private func recoverWithRetries() throws {
        var attempt = 1
        while true {
            do { return try recoverLocked() }
            catch {
                guard attempt < Self.recoveryAttempts, UpdateFailureDetail.isTransient(error) else { throw error }
                attempt += 1
                progress.note("Still restoring the previous helper (try \(attempt) of \(Self.recoveryAttempts))")
                pause(Self.recoveryPause)
            }
        }
    }
    static let recoveryAttempts = 3
    static let recoveryPause: TimeInterval = 10

    public func recover() throws {
        try locked { try recoverLocked() }
    }

    private func recoverLocked() throws {
        guard var journal = try journal() else { throw MigrationError.recovery("There is no interrupted runtime update.") }
        if journal.state == "rolled_back" { return }
        guard journal.state == "pending" else { throw MigrationError.recovery("A completed runtime update cannot be recovered automatically.") }
        let work = stage(journal.id)
        let oldOwnership = try read(work.appendingPathComponent("agents.old.json"))
        let newOwnership = try read(work.appendingPathComponent("agents.new.json"))
        guard digest(oldOwnership) == journal.oldOwnershipHash, digest(newOwnership) == journal.newOwnershipHash else {
            throw MigrationError.recovery("An ownership backup changed; recovery refused to overwrite it.")
        }
        let currentOwnership = try read(ownership)
        guard let object = try JSONSerialization.jsonObject(with: currentOwnership) as? [String: Any],
              Set(object.keys) == Set(["version", "items"]), (object["version"] as? NSNumber)?.intValue == 1,
              let items = object["items"] as? [[String: String]], items.count == Agent.allCases.count,
              Set(items.compactMap { $0["label"] }) == Set(Agent.allCases.map(\.rawValue)),
              items.allSatisfy({ entry in
                  guard Set(entry.keys) == Set(["label", "file", "hash"]),
                        let label = entry["label"], let agent = Agent(rawValue: label),
                        entry["file"] == plist(agent).path, let hash = entry["hash"] else { return false }
                  return hash == journal.oldAgentHashes[label] || hash == journal.newAgentHashes[label]
              }) else {
            throw MigrationError.recovery("Agent ownership changed; recovery refused to overwrite it.")
        }
        var currentEntries: [[String: String]] = []
        for agent in Agent.allCases {
            let old = try read(work.appendingPathComponent("\(agent.rawValue).old.plist"))
            let new = try read(work.appendingPathComponent("\(agent.rawValue).new.plist"))
            let current = digest(try read(plist(agent)))
            guard digest(old) == journal.oldAgentHashes[agent.rawValue], digest(new) == journal.newAgentHashes[agent.rawValue],
                  current == journal.oldAgentHashes[agent.rawValue] || current == journal.newAgentHashes[agent.rawValue] else {
                throw MigrationError.recovery("An agent or backup changed; recovery refused to overwrite it.")
            }
            currentEntries.append(["label": agent.rawValue, "file": plist(agent).path, "hash": current])
        }
        let processes = try captureProcesses(root, root)
        let temporaryOwnership = try JSONSerialization.data(withJSONObject: ["version": 1, "items": currentEntries], options: .prettyPrinted)
        try write(temporaryOwnership, to: ownership)
        for agent in [Agent.watcher, Agent.chrome] {
            guard try client().installed(agent) else { throw MigrationError.recovery("Agent ownership could not be verified.") }
            if try client().loaded(agent) { try client().bootout(agent) }
            guard try !client().loaded(agent) else { throw MigrationError.recovery("An agent remains loaded during recovery.") }
        }
        try verifyStopped(processes)
        let stagedRuntime = work.appendingPathComponent("runtime")
        _ = try ManagedRuntime().verify(at: runtime)
        _ = try ManagedRuntime().verify(at: stagedRuntime)
        let activeHash = digest(try read(runtime.appendingPathComponent("manifest.json")))
        let stagedHash = digest(try read(stagedRuntime.appendingPathComponent("manifest.json")))
        if activeHash == journal.newRuntimeHash && stagedHash == journal.oldRuntimeHash {
            guard journal.originalSchema != nil, journal.historyHash != nil else {
                throw MigrationError.recovery("Runtime recovery requires a verified history backup.")
            }
            guard renamex_np(runtime.path, stagedRuntime.path, UInt32(RENAME_SWAP)) == 0 else {
                throw MigrationError.recovery("Runtime restore failed (POSIX code \(errno)).")
            }
        } else if activeHash != journal.oldRuntimeHash || stagedHash != journal.newRuntimeHash {
            throw MigrationError.recovery("Runtime files changed; recovery refused to overwrite them.")
        }
        if let oldSchema = journal.originalSchema, let historyHash = journal.historyHash {
            let backup = work.appendingPathComponent("history.sqlite")
            guard try digestFile(backup) == historyHash else {
                throw MigrationError.recovery("The private history backup changed; recovery stopped.")
            }
            if let oldSchema = journal.originalContactsSchema, let contactsHash = journal.contactsHash {
                let backup = work.appendingPathComponent("contacts.sqlite")
                guard try digestFile(backup) == contactsHash else {
                    throw MigrationError.recovery("The private contacts backup changed; recovery stopped.")
                }
                try HistoryBackup().cleanupSnapshot(in: work)
                let current = work.appendingPathComponent("contacts-before-rollback-\(UUID().uuidString).sqlite")
                try HistoryBackup().copy(from: contactsDatabase, to: current,
                                         tables: ["contacts", "observations", "event_labels"])
                if Int(try HistoryBackup().schemaVersion(ofPrivateCopy: current)) != oldSchema {
                    try HistoryBackup().restore(from: backup, to: contactsDatabase,
                                                tables: ["contacts", "observations", "event_labels"])
                }
            }
            try HistoryBackup().cleanupSnapshot(in: work)
            let current = work.appendingPathComponent("history-before-rollback-\(UUID().uuidString).sqlite")
            try HistoryBackup().copy(from: history, to: current)
            if Int(try HistoryBackup().schemaVersion(ofPrivateCopy: current)) != oldSchema {
                try HistoryBackup().restore(from: backup, to: history)
            }
        }
        for agent in Agent.allCases {
            try write(try read(work.appendingPathComponent("\(agent.rawValue).old.plist")),
                      to: plist(agent), mode: mode_t(journal.oldAgentModes[agent.rawValue]!))
        }
        try write(oldOwnership, to: ownership)
        try validateConfig(try client().nodePath(), client().helperDirectory, root.appendingPathComponent("helper/config.json"))
        let previous = WatcherSnapshot(checkout: root)
        let started = Date()
        try AgentController(client: client(), verifyWatcher: { try verifyStarted(root, previous, started) }).start()
        try requireHealthy(root)
        try HistoryBackup().cleanupSnapshot(in: work)
        journal.state = "rolled_back"
        try save(journal)
    }
}

private func updateReason(_ error: Error) -> String {
    if let error = error as? MigrationError { return error.localizedDescription }
    if let error = error as? ControlError { return error.localizedDescription }
    if let error = error as? RuntimeError { return error.localizedDescription }
    if let error = error as? HistoryBackupError { return error.localizedDescription }
    if let error = error as? ValidationFailure { return error.localizedDescription }
    return "a local file or command operation failed"
}
