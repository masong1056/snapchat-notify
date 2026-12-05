import Foundation
import Darwin
import CSQLite
import CoreFoundation

public struct Contact: Decodable, Identifiable {
    public let handle: String
    public let displayName: String
    public let lastSeen: String?
    public let count: Int
    public let selected: Bool
    public let multipleNames: Bool
    public let duplicateName: Bool
    public var id: String { handle }
}

public struct DiscoveryStatus: Decodable {
    public let active: Bool
    public let expires: Double?

    public static func read(dataDirectory: URL, now: Date = Date()) throws -> DiscoveryStatus {
        let file = dataDirectory.appendingPathComponent("contacts-discovery.json")
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW)
        if fd < 0 {
            if errno == ENOENT { return DiscoveryStatus(active: false, expires: nil) }
            throw ContactsError.unavailable
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var metadata = stat()
        guard fstat(fd, &metadata) == 0, (metadata.st_mode & S_IFMT) == S_IFREG, metadata.st_size <= 1024 else {
            return DiscoveryStatus(active: false, expires: nil)
        }
        let data = try handle.readToEnd() ?? Data()
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              Set(object.keys) == Set(["version", "started", "expires"]) else {
            return DiscoveryStatus(active: false, expires: nil)
        }
        func integer(_ value: Any?) -> Int64? {
            guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  number.doubleValue >= 0, number.doubleValue <= 9_007_199_254_740_991,
                  number.doubleValue.rounded() == number.doubleValue else { return nil }
            return number.int64Value
        }
        guard integer(object["version"]) == 1,
              let started = integer(object["started"]), let expires = integer(object["expires"]),
              expires >= started, [600_000, 3_600_000, 86_400_000].contains(expires - started),
              now.timeIntervalSince1970 * 1000 >= Double(started),
              now.timeIntervalSince1970 * 1000 < Double(expires) else {
            return DiscoveryStatus(active: false, expires: nil)
        }
        return DiscoveryStatus(active: true, expires: Double(expires))
    }
}

public struct ContactsSnapshot: Decodable {
    public let contacts: [Contact]
    public let discovery: DiscoveryStatus
}

public enum ContactsError: LocalizedError {
    case unavailable, invalid, missing, timeout
    public var errorDescription: String? {
        switch self {
        case .unavailable: return "Contacts are unavailable. Check that the managed runtime is updated."
        case .invalid: return "The contact name or response is invalid."
        case .missing: return "The selected contact no longer exists. Reload the contact list."
        case .timeout: return "The contacts operation timed out."
        }
    }
}

public struct ContactsClient {
    public let checkout: URL
    public let home: URL
    public init(checkout: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.checkout = checkout.standardizedFileURL
        self.home = home.standardizedFileURL
    }

    private struct Input: Encodable {
        let handle: String?
        let name: String?
    }
    private struct Reply: Decodable { let ok: Bool }
    private struct DiscoveryReport: Codable {
        enum TagCount: String, Codable { case zero, one, multiple, invalid }
        enum Reason: String, Codable {
            case recorded, invalid_tag, tag_conflicts_target, target_uuid_not_observed, invalid_title, storage_error
        }
        struct Event: Codable {
            let discovery_active: Bool
            let is_target: Bool
            let tag_candidates: TagCount
            let tag_matches_target: Bool
            let uuid_matches_target: Bool
            let reason: Reason
        }
        struct Counts: Codable {
            let contacts: Int
            let observations: Int
            let current_target: Int
        }
        let discovery_active: Bool
        let target: Event?
        let non_target: Event?
        let counts: Counts?
    }
    private final class Output {
        let lock = NSLock()
        var data = Data()
        var exceeded = false
    }
    private func call(_ action: String, arguments: [String] = [], input: Input? = nil) throws -> Data {
        let client = LaunchctlClient(checkout: checkout, home: home)
        let node: String
        do { node = try client.nodePath() } catch { throw ContactsError.unavailable }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: node)
        process.arguments = [client.helperDirectory.appendingPathComponent("cli.js").path, "contacts", action] + arguments
        var environment = ["HOME": home.path,
                           "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        if client.isManaged { environment["SNAP_HOME"] = checkout.appendingPathComponent("helper").path }
        process.environment = environment
        let output = Pipe()
        let inputPipe = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = inputPipe
        do { try process.run() } catch { throw ContactsError.unavailable }
        try? output.fileHandleForWriting.close()
        try? inputPipe.fileHandleForReading.close()
        let buffer = Output()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            while true {
                let part = output.fileHandleForReading.readData(ofLength: 8192)
                if part.isEmpty { break }
                buffer.lock.withLock {
                    if buffer.data.count + part.count <= 1_048_576 { buffer.data.append(part) }
                    else { buffer.exceeded = true }
                }
            }
            done.signal()
        }
        do {
            if let input { try inputPipe.fileHandleForWriting.write(contentsOf: JSONEncoder().encode(input)) }
            try inputPipe.fileHandleForWriting.close()
        } catch {
            Darwin.kill(process.processIdentifier, SIGKILL)
            process.waitUntilExit()
            _ = done.wait(timeout: .now() + 2)
            throw ContactsError.unavailable
        }
        let deadline = Date().addingTimeInterval(10)
        while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if process.isRunning {
            Darwin.kill(process.processIdentifier, SIGKILL)
            process.waitUntilExit()
            _ = done.wait(timeout: .now() + 2)
            throw ContactsError.timeout
        }
        process.waitUntilExit()
        guard done.wait(timeout: .now() + 2) == .success, process.terminationStatus == 0 else {
            throw ContactsError.unavailable
        }
        return try buffer.lock.withLock {
            guard !buffer.exceeded else { throw ContactsError.invalid }
            return buffer.data
        }
    }
    private func command(_ action: String, arguments: [String] = [], input: Input? = nil) throws {
        let data = try call(action, arguments: arguments, input: input)
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data),
              reply.ok else { throw ContactsError.unavailable }
    }
    public func list() throws -> ContactsSnapshot {
        let data = try call("list")
        guard let result = try? JSONDecoder().decode(ContactsSnapshot.self, from: data),
              result.contacts.allSatisfy({ contact in
                  contact.handle.range(of: "^[0-9a-f]{20}$", options: .regularExpression) != nil &&
                  !contact.displayName.isEmpty && contact.displayName.utf16.count <= 128 &&
                  contact.displayName.range(of: #"(?i)[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"#, options: .regularExpression) == nil &&
                  !contact.displayName.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) &&
                  contact.count >= 0
              }) else { throw ContactsError.invalid }
        return result
    }
    public func discoveryStatus() throws -> DiscoveryStatus {
        let data = try call("state")
        guard let value = try? JSONDecoder().decode(DiscoveryStatus.self, from: data) else { throw ContactsError.invalid }
        return value
    }
    public func discoveryDiagnostic() throws -> String {
        let data = try call("diagnostic")
        guard let report = try? JSONDecoder().decode(DiscoveryReport.self, from: data),
              report.target.map({ $0.discovery_active && $0.is_target }) ?? true,
              report.non_target.map({ $0.discovery_active && !$0.is_target }) ?? true,
              report.counts.map({ $0.contacts >= 0 && $0.observations >= 0 && (0...1).contains($0.current_target) }) ?? true else {
            throw ContactsError.invalid
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let output = String(data: try encoder.encode(report), encoding: .utf8) else { throw ContactsError.invalid }
        return output
    }
    public func start(minutes: Int) throws {
        guard [10, 60, 1440].contains(minutes) else { throw ContactsError.invalid }
        try command("start", arguments: [String(minutes)])
    }
    public func stop() throws { try command("stop") }
    public func stopAndVerifyDiscovery() throws {
        try stop()
        guard try !discoveryStatus().active else { throw ContactsError.unavailable }
    }
    private func validatedName(_ value: String) throws -> String {
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        guard !name.isEmpty, name.utf16.count <= 128,
              !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              name.range(of: #"(?i)[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"#, options: .regularExpression) == nil else {
            throw ContactsError.invalid
        }
        return name
    }
    public func rename(handle: String, name: String) throws {
        try command("rename", input: Input(handle: handle, name: validatedName(name)))
    }
    public func nicknameCurrent(_ name: String) throws {
        try command("nickname-current", input: Input(handle: nil, name: validatedName(name)))
    }
    public func forget(handle: String) throws { try command("forget", input: Input(handle: handle, name: nil)) }
    public func forgetAll() throws { try command("forget-all") }
    public func pin(handle: String) throws { try command("pin", input: Input(handle: handle, name: nil)) }

    public func resolveForSettings(handle: String, expectedName: String) throws -> String {
        guard handle.range(of: "^[0-9a-f]{20}$", options: .regularExpression) != nil else { throw ContactsError.invalid }
        let file = checkout.appendingPathComponent("helper/data/contacts.sqlite")
        var metadata = stat()
        guard lstat(file.path, &metadata) == 0, (metadata.st_mode & S_IFMT) == S_IFREG else { throw ContactsError.missing }
        var db: OpaquePointer?
        guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            if db != nil { sqlite3_close(db) }
            throw ContactsError.unavailable
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 3000)
        var statement: OpaquePointer?
        let query = """
        SELECT candidate, COALESCE(nickname, (SELECT name FROM observations o WHERE o.handle=c.handle
          ORDER BY last_seen DESC, name LIMIT 1), 'Unnamed target') FROM contacts c WHERE handle=?
        """
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
            throw ContactsError.unavailable
        }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(statement, 1, handle, -1, transient)
        guard sqlite3_step(statement) == SQLITE_ROW, let value = sqlite3_column_text(statement, 0),
              let name = sqlite3_column_text(statement, 1), String(cString: name) == expectedName else { throw ContactsError.missing }
        let candidate = String(cString: value).lowercased()
        guard candidate.range(of: #"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"#,
                              options: .regularExpression) != nil else { throw ContactsError.invalid }
        return candidate
    }
}
