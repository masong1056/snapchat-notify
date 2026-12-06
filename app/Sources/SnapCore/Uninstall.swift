import Foundation
import Darwin
import CryptoKit

public struct ManagedUninstall {
    public let home: URL
    public let runner: CommandRunning
    public let captureProcesses: (URL, URL) throws -> [Int32]
    public let verifyStopped: ([Int32]) throws -> Void
    private let checkpoint: (String) throws -> Void
    private let marker = "SnapchatNotify-uninstall.json"
    private let lockName = "SnapchatNotify-uninstall.lock"
    private let rootName = "SnapchatNotify"

    private struct Journal: Codable {
        let version: Int
        let phase: String
        let hashes: [String: String]
        let device: Int64
        let inode: UInt64
    }

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser, runner: CommandRunning = ProcessRunner(),
                captureProcesses: @escaping (URL, URL) throws -> [Int32], verifyStopped: @escaping ([Int32]) throws -> Void,
                checkpoint: @escaping (String) throws -> Void = { _ in }) {
        self.home = home.standardizedFileURL
        self.runner = runner
        self.captureProcesses = captureProcesses
        self.verifyStopped = verifyStopped
        self.checkpoint = checkpoint
    }

    private var root: URL { home.appendingPathComponent("Library/Application Support/SnapchatNotify") }

    private func directory(_ parent: Int32, _ name: String) throws -> Int32 {
        let fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw ControlError.unavailable("A removal directory is missing or unsafe. No further files were removed.") }
        return fd
    }

    private func directories() throws -> (Int32, Int32) {
        let base = open(home.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard base >= 0 else { throw ControlError.unavailable("Cannot safely open the home folder.") }
        defer { close(base) }
        let library = try directory(base, "Library")
        defer { close(library) }
        let support = try directory(library, "Application Support")
        do {
            let agents = try directory(library, "LaunchAgents")
            return (support, agents)
        } catch { close(support); throw error }
    }

    private func readFile(_ parent: Int32, _ name: String, missing: Bool = false) throws -> Data? {
        let fd = openat(parent, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 && errno == ENOENT && missing { return nil }
        guard fd >= 0 else { throw ControlError.unavailable("A removal record or agent file cannot be safely read.") }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var metadata = stat()
        guard fstat(fd, &metadata) == 0, (metadata.st_mode & S_IFMT) == S_IFREG,
              metadata.st_size >= 0, metadata.st_size <= 1_048_576 else {
            throw ControlError.unavailable("A removal record or agent file is not a regular file.")
        }
        return try file.readToEnd() ?? Data()
    }

    private func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func lock(_ support: Int32) throws -> Int32 {
        let fd = openat(support, lockName, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ControlError.unavailable("Cannot safely lock removal.") }
        var metadata = stat()
        guard fstat(fd, &metadata) == 0, (metadata.st_mode & S_IFMT) == S_IFREG,
              metadata.st_uid == getuid(), (metadata.st_mode & 0o777) == 0o600,
              metadata.st_nlink == 1, flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            throw ControlError.unavailable("Removal is already running or its lock is unsafe.")
        }
        return fd
    }

    private func journal(_ support: Int32) throws -> Journal? {
        guard let data = try readFile(support, marker, missing: true) else { return nil }
        guard let value = try? JSONDecoder().decode(Journal.self, from: data), value.version == 1,
              ["agents", "data"].contains(value.phase),
              value.inode != 0,
              Set(value.hashes.keys) == Set(Agent.allCases.map(\.rawValue)),
              value.hashes.values.allSatisfy({ $0.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil }) else {
            throw ControlError.unavailable("The removal record is invalid. No further files were removed.")
        }
        return value
    }

    public func hasPendingRemoval() throws -> Bool {
        let (support, agents) = try directories()
        defer { close(support); close(agents) }
        return try journal(support) != nil
    }

    private func writeJournal(_ value: Journal, support: Int32, replacing: Bool) throws {
        let name = replacing ? ".snap-uninstall-\(UUID().uuidString)" : marker
        let fd = openat(support, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ControlError.failed("Could not create the removal record.") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: JSONEncoder().encode(value))
            guard fsync(fd) == 0 else { throw ControlError.failed("Could not save the removal record.") }
            try handle.close()
            if replacing {
                guard renameat(support, name, support, marker) == 0 else { throw ControlError.failed("Could not update the removal record.") }
            }
            guard fsync(support) == 0 else { throw ControlError.failed("Could not save the removal record.") }
        } catch {
            try? handle.close()
            if replacing { _ = unlinkat(support, name, 0) }
            throw error
        }
    }

    private func removeContents(_ fd: Int32, device: dev_t, skipRootLock: Bool = false) throws {
        let duplicate = dup(fd)
        guard duplicate >= 0, let stream = fdopendir(duplicate) else {
            if duplicate >= 0 { close(duplicate) }
            throw ControlError.failed("Could not inspect a removal directory.")
        }
        defer { closedir(stream) }
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                if errno != 0 { throw ControlError.failed("Could not inspect all removal files.") }
                break
            }
            let name = withUnsafePointer(to: entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
            }
            if name == "." || name == ".." { continue }
            if skipRootLock && name == ".runtime-update.lock" { continue }
            var metadata = stat()
            guard fstatat(fd, name, &metadata, AT_SYMLINK_NOFOLLOW) == 0 else {
                if errno == ENOENT { continue }
                throw ControlError.failed("Could not inspect a removal file.")
            }
            guard metadata.st_dev == device else { throw ControlError.unavailable("A mounted filesystem was found inside the app's data; it was not removed.") }
            if (metadata.st_mode & S_IFMT) == S_IFDIR {
                let child = try directory(fd, name)
                do {
                    var actual = stat()
                    guard fstat(child, &actual) == 0, actual.st_dev == metadata.st_dev, actual.st_ino == metadata.st_ino else {
                        throw ControlError.unavailable("A removal directory changed; no further files were removed.")
                    }
                    try removeContents(child, device: device)
                    close(child)
                } catch {
                    close(child)
                    throw error
                }
                var current = stat()
                guard fstatat(fd, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
                      current.st_dev == metadata.st_dev, current.st_ino == metadata.st_ino,
                      (current.st_mode & S_IFMT) == S_IFDIR else {
                    throw ControlError.unavailable("A removal directory changed; no further files were removed.")
                }
                guard unlinkat(fd, name, AT_REMOVEDIR) == 0 || errno == ENOENT else {
                    throw ControlError.failed("Could not remove a data directory. Resume removal to retry.")
                }
            } else {
                guard unlinkat(fd, name, 0) == 0 || errno == ENOENT else {
                    throw ControlError.failed("Could not remove a data file. Resume removal to retry.")
                }
                try checkpoint("removed-data")
            }
        }
    }

    public func remove() throws {
        let bundlePath = Bundle.main.bundleURL.resolvingSymlinksInPath().standardizedFileURL.path
        let rootPath = root.resolvingSymlinksInPath().standardizedFileURL.path
        guard bundlePath != rootPath && !bundlePath.hasPrefix(rootPath + "/") else {
            throw ControlError.unavailable("Move the app outside its data folder before removing its data.")
        }
        let (support, agents) = try directories()
        defer { close(support); close(agents) }
        let lockFD = try lock(support)
        defer { close(lockFD) }
        defer {
            if (try? journal(support)) == nil { _ = unlinkat(support, lockName, 0) }
        }
        let client = LaunchctlClient(checkout: root, home: home, runner: runner)
        let existing = try journal(support)
        let openedRoot = openat(support, rootName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if openedRoot < 0 && (errno != ENOENT || existing?.phase != "data") {
            throw ControlError.unavailable("The managed data folder is missing or unsafe.")
        }
        defer { if openedRoot >= 0 { close(openedRoot) } }
        var rootLock: Int32 = -1
        if openedRoot >= 0 {
            rootLock = openat(openedRoot, ".runtime-update.lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
            var info = stat()
            guard rootLock >= 0, fstat(rootLock, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
                  flock(rootLock, LOCK_EX | LOCK_NB) == 0 else {
                if rootLock >= 0 { close(rootLock) }
                throw ControlError.unavailable("Another setup or update is in progress, or its lock is unsafe.")
            }
        }
        defer { if rootLock >= 0 { close(rootLock) } }
        var rootIdentity: (Int64, UInt64)?
        if existing?.phase != "data" {
            let rootFD = try directory(support, rootName)
            do {
                var metadata = stat()
                var parent = stat()
                var lockedRoot = stat()
                guard fstat(rootFD, &metadata) == 0, fstat(support, &parent) == 0,
                      fstat(openedRoot, &lockedRoot) == 0, metadata.st_dev == lockedRoot.st_dev,
                      metadata.st_ino == lockedRoot.st_ino, metadata.st_uid == getuid(),
                      metadata.st_dev == parent.st_dev else {
                    throw ControlError.unavailable("The managed data folder's ownership cannot be verified.")
                }
                let identity = (Int64(metadata.st_dev), UInt64(metadata.st_ino))
                rootIdentity = identity
                if let existing, identity.0 != existing.device || identity.1 != existing.inode {
                    throw ControlError.unavailable("The managed data folder changed; removal cannot continue.")
                }
                let helper = try directory(rootFD, "helper")
                defer { close(helper) }
                let data = try directory(helper, "data")
                defer { close(data) }
                guard try readFile(data, "agents.json") != nil else {
                    throw ControlError.unavailable("The agent ownership record is missing.")
                }
                close(rootFD)
            } catch {
                close(rootFD)
                throw error
            }
        }
        let state: Journal
        if let existing {
            state = existing
        } else {
            let checks = LiveMigrationChecks(home: home, runner: runner)
            guard try checks.service().journal()?.state != "pending",
                  try checks.runtimeUpdateService().journal()?.state != "pending",
                  try !["pending", "awaiting_sign_in"].contains(checks.profileSwitchService().journal()?.state ?? ""),
                  try !["pending", "awaiting_sign_in"].contains(checks.freshSetupService().journal()?.state ?? "") else {
                throw ControlError.unavailable("Complete or recover the current setup or update before removing data.")
            }
            var hashes: [String: String] = [:]
            for agent in Agent.allCases {
                guard try client.installed(agent),
                      let data = try readFile(agents, "\(agent.rawValue).plist") else {
                    throw ControlError.unavailable("The app's agent ownership could not be verified. No files were removed.")
                }
                _ = try client.loaded(agent)
                hashes[agent.rawValue] = digest(data)
            }
            guard let ownedIdentity = rootIdentity else { throw ControlError.failed("App data identity is unavailable.") }
            let value = Journal(version: 1, phase: "agents", hashes: hashes, device: ownedIdentity.0, inode: ownedIdentity.1)
            try writeJournal(value, support: support, replacing: false)
            state = value
        }
        let processes = try captureProcesses(root, root)
        if state.phase == "agents" {
            for agent in [Agent.watcher, .chrome] {
                if let data = try readFile(agents, "\(agent.rawValue).plist", missing: true) {
                    guard digest(data) == state.hashes[agent.rawValue], try client.installed(agent) else {
                        throw ControlError.unavailable("An agent changed; no further files were removed.")
                    }
                    if try client.loaded(agent) { try client.bootout(agent) }
                    guard try !client.loaded(agent) else { throw ControlError.failed("An agent is still running.") }
                } else if try client.loaded(agent) {
                    throw ControlError.unavailable("An unowned agent is running; no files were removed.")
                }
            }
            try verifyStopped(processes)
            try checkpoint("stopped")
            for agent in [Agent.watcher, .chrome] {
                let name = "\(agent.rawValue).plist"
                if let data = try readFile(agents, name, missing: true) {
                    guard digest(data) == state.hashes[agent.rawValue], try client.installed(agent), try !client.loaded(agent) else {
                        throw ControlError.unavailable("An agent changed; no further files were removed.")
                    }
                    guard unlinkat(agents, name, 0) == 0 else { throw ControlError.failed("Could not remove an agent file. Resume removal to retry.") }
                    try checkpoint("removed-\(agent.rawValue)")
                }
            }
            try writeJournal(Journal(version: 1, phase: "data", hashes: state.hashes,
                                     device: state.device, inode: state.inode), support: support, replacing: true)
        } else {
            for agent in Agent.allCases {
                guard try readFile(agents, "\(agent.rawValue).plist", missing: true) == nil,
                      try !client.loaded(agent) else {
                    throw ControlError.unavailable("An agent reappeared; app data was not removed.")
                }
            }
            try verifyStopped(processes)
        }
        for agent in Agent.allCases {
            guard try readFile(agents, "\(agent.rawValue).plist", missing: true) == nil,
                  try !client.loaded(agent) else {
                throw ControlError.unavailable("An agent reappeared; app data was not removed.")
            }
        }
        try checkpoint("data")
        let rootFD = openat(support, rootName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if rootFD < 0 {
            guard errno == ENOENT else { throw ControlError.unavailable("App data is not a safe directory.") }
        } else {
            defer { close(rootFD) }
            var metadata = stat()
            guard fstat(rootFD, &metadata) == 0, Int64(metadata.st_dev) == state.device,
                  UInt64(metadata.st_ino) == state.inode, metadata.st_uid == getuid() else {
                throw ControlError.unavailable("The app data folder changed; removal cannot continue.")
            }
            try removeContents(rootFD, device: metadata.st_dev, skipRootLock: true)
            var lockInfo = stat()
            var lockPathInfo = stat()
            guard rootLock >= 0, fstat(rootLock, &lockInfo) == 0,
                  fstatat(rootFD, ".runtime-update.lock", &lockPathInfo, AT_SYMLINK_NOFOLLOW) == 0,
                  lockInfo.st_dev == lockPathInfo.st_dev, lockInfo.st_ino == lockPathInfo.st_ino,
                  (lockPathInfo.st_mode & S_IFMT) == S_IFREG,
                  unlinkat(rootFD, ".runtime-update.lock", 0) == 0 else {
                throw ControlError.unavailable("The installation lock changed; resume removal after reviewing it.")
            }
            var current = stat()
            guard fstatat(support, rootName, &current, AT_SYMLINK_NOFOLLOW) == 0,
                  current.st_dev == metadata.st_dev, current.st_ino == metadata.st_ino,
                  (current.st_mode & S_IFMT) == S_IFDIR else {
                throw ControlError.unavailable("The app data folder changed; resume removal after reviewing it.")
            }
            guard unlinkat(support, rootName, AT_REMOVEDIR) == 0 || errno == ENOENT else {
                throw ControlError.failed("Could not remove app data. Resume removal to retry.")
            }
        }
    }

    public func finish() throws {
        let (support, agents) = try directories()
        defer { close(support); close(agents) }
        let lockFD = try lock(support)
        defer { close(lockFD) }
        guard let value = try journal(support), value.phase == "data" else {
            throw ControlError.unavailable("Removal is not ready to finish.")
        }
        var info = stat()
        guard fstatat(support, rootName, &info, AT_SYMLINK_NOFOLLOW) != 0 && errno == ENOENT else {
            throw ControlError.unavailable("App data is still present. Resume removal.")
        }
        guard unlinkat(support, lockName, 0) == 0, unlinkat(support, marker, 0) == 0, fsync(support) == 0 else {
            throw ControlError.failed("Could not finish removal. Resume removal to retry.")
        }
    }
}
