import Foundation
import Darwin
import CryptoKit

/// What the Remote Devices screen shows. Read from `helper/cli.js remote snapshot`, which is read-only.
public struct RemoteSnapshot: Equatable, Sendable {
    public struct Gateway: Equatable, Sendable {
        public let state: String
        public let address: String?
        public let port: Int?
        public let streams: Int
    }
    public struct Pairing: Equatable, Sendable {
        public let code: String
        public let expiresAt: Date
    }
    public struct Request: Equatable, Sendable, Identifiable {
        public let id: String
        public let nickname: String
        public let hostname: String
        public let os: String
        public let clientVersion: String
    }
    public struct Device: Equatable, Sendable, Identifiable {
        public let id: String
        public let nickname: String
        public let hostname: String
        public let os: String
        public let clientVersion: String
        public let lastSeen: Date?
    }
    public struct Target: Equatable, Sendable, Identifiable {
        public let id: String
        public let enabled: Bool
        public let label: String?
        public let localName: String?
    }

    public let enabled: Bool
    public let port: Int
    public let gateway: Gateway?
    public let tailscaleAddress: String?
    public let fingerprint: String?
    public let pairing: Pairing?
    public let pending: [Request]
    public let devices: [Device]
    public let targets: [Target]

    public static let off = RemoteSnapshot(enabled: false, port: 47631, gateway: nil, tailscaleAddress: nil, fingerprint: nil,
                                           pairing: nil, pending: [], devices: [], targets: [])
}

public enum RemoteAdminError: LocalizedError, Equatable {
    case unavailable, outdatedRuntime, invalid, busy, noSession, timeout, failed
    public var errorDescription: String? {
        switch self {
        case .unavailable: return "Remote can't be reached. Check that the managed runtime is installed."
        case .outdatedRuntime: return "This Mac's runtime is too old for Remote. Update the runtime from Settings, then try again."
        case .invalid: return "Remote returned something unexpected, so nothing was changed on screen."
        case .busy: return "A pairing code is already showing. Use it, or cancel it first."
        case .noSession: return "Log in to macOS first, then try again."
        case .timeout: return "Remote took too long to answer."
        case .failed: return "Remote couldn't finish that. The details were not recorded to protect your privacy; try again."
        }
    }
}

public enum RemoteSnapshotParser {
    private static func fail() -> RemoteAdminError { .invalid }

    static func text(_ value: Any?, max: Int = 100, optional: Bool = false) throws -> String? {
        if value == nil || value is NSNull {
            if optional { return nil }
            throw fail()
        }
        guard let string = value as? String, !string.isEmpty, string.utf16.count <= max,
              !string.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { throw fail() }
        return string
    }

    static func matches(_ value: String, _ pattern: String) -> Bool {
        value.range(of: pattern, options: .regularExpression) != nil
    }

    static func integer(_ value: Any?, range: ClosedRange<Int>) throws -> Int {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.rounded() == number.doubleValue, range.contains(number.intValue) else { throw fail() }
        return number.intValue
    }

    static func date(_ value: Any?) throws -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let string = value as? String, string.count <= 40, let date = formatter.date(from: string) else { throw fail() }
        return date
    }

    public static func parse(_ data: Data) throws -> RemoteSnapshot {
        guard data.count <= 262_144, let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              (root["version"] as? NSNumber)?.intValue == 1, let enabled = root["enabled"] as? Bool else { throw fail() }
        let port = try integer(root["port"], range: 1024...65535)

        var gateway: RemoteSnapshot.Gateway?
        if let object = root["gateway"] as? [String: Any] {
            let state = try text(object["state"], max: 40) ?? ""
            guard matches(state, "^[a-z_-]{1,40}$") else { throw fail() }
            let address = try text(object["address"], max: 45, optional: true)
            if let address, !matches(address, "^[0-9.]{7,15}$") { throw fail() }
            let gatewayPort = object["port"] is NSNull || object["port"] == nil ? nil : try integer(object["port"], range: 1024...65535)
            gateway = .init(state: state, address: address, port: gatewayPort, streams: try integer(object["streams"], range: 0...1000))
        } else if root["gateway"] != nil && !(root["gateway"] is NSNull) { throw fail() }

        let tailscale = try text(root["tailscale_address"], max: 45, optional: true)
        if let tailscale, !matches(tailscale, "^[0-9.]{7,15}$") { throw fail() }
        let fingerprint = try text(root["fingerprint"], max: 80, optional: true)
        if let fingerprint, !matches(fingerprint, "^[0-9a-f -]{12,80}$") { throw fail() }

        var pairing: RemoteSnapshot.Pairing?
        if let object = root["pairing"] as? [String: Any] {
            let code = try text(object["code"], max: 9) ?? ""
            guard matches(code, "^[A-Z2-9]{4}-[A-Z2-9]{4}$") else { throw fail() }
            pairing = .init(code: code, expiresAt: try date(object["expires_at"]))
        } else if root["pairing"] != nil && !(root["pairing"] is NSNull) { throw fail() }

        func list(_ key: String, max: Int) throws -> [[String: Any]] {
            guard let items = root[key] as? [[String: Any]], items.count <= max else { throw fail() }
            return items
        }
        func shortId(_ value: Any?) throws -> String {
            let id = try text(value, max: 8) ?? ""
            guard matches(id, "^[0-9a-f]{8}$") else { throw fail() }
            return id
        }
        let pending = try list("pending", max: 20).map { item in
            RemoteSnapshot.Request(id: try shortId(item["id"]), nickname: try text(item["nickname"]) ?? "",
                                   hostname: try text(item["hostname"]) ?? "", os: try text(item["os"], max: 40) ?? "",
                                   clientVersion: try text(item["client_version"], max: 40) ?? "")
        }
        let devices = try list("devices", max: 50).map { item in
            RemoteSnapshot.Device(id: try shortId(item["id"]), nickname: try text(item["nickname"]) ?? "",
                                  hostname: try text(item["hostname"]) ?? "", os: try text(item["os"], max: 40) ?? "",
                                  clientVersion: try text(item["client_version"], max: 40) ?? "",
                                  lastSeen: item["last_seen"] is NSNull || item["last_seen"] == nil ? nil : try date(item["last_seen"]))
        }
        let targets = try list("targets", max: 20).map { item in
            let id = try text(item["id"], max: 32) ?? ""
            guard matches(id, "^[0-9a-f]{32}$"), let isEnabled = item["enabled"] as? Bool else { throw fail() }
            return RemoteSnapshot.Target(id: id, enabled: isEnabled, label: try text(item["label"], max: 64, optional: true),
                                         localName: try text(item["local_name"], max: 256, optional: true))
        }
        guard Set(devices.map(\.id)).count == devices.count, Set(pending.map(\.id)).count == pending.count,
              Set(targets.map(\.id)).count == targets.count else { throw fail() }
        return RemoteSnapshot(enabled: enabled, port: port, gateway: gateway, tailscaleAddress: tailscale, fingerprint: fingerprint,
                              pairing: pairing, pending: pending, devices: devices, targets: targets)
    }
}

/// Runs the bundled helper's `remote` commands. Output is parsed, never logged. No shell is involved.
public struct RemoteAdminClient: Sendable {
    public typealias Run = @Sendable (_ arguments: [String]) throws -> Data
    private let run: Run

    public init(run: @escaping Run) { self.run = run }

    public init(checkout: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        let client = LaunchctlClient(checkout: checkout, home: home)
        self.run = { arguments in
            let node: String
            do { node = try client.nodePath() } catch { throw RemoteAdminError.unavailable }
            var environment = ["HOME": client.home.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
            if client.isManaged {
                environment["SNAP_HOME"] = client.checkout.appendingPathComponent("helper").path
                guard let manifest = try? Data(contentsOf: client.checkout.appendingPathComponent("runtime/manifest.json")) else {
                    throw RemoteAdminError.unavailable
                }
                environment["SNAP_RUNTIME_SHA256"] = SHA256.hash(data: manifest).map { String(format: "%02x", $0) }.joined()
            }
            return try RemoteAdminClient.execute(node: node, cli: client.helperDirectory.appendingPathComponent("cli.js").path,
                                                 arguments: arguments, environment: environment)
        }
    }

    private final class Capture {
        let lock = NSLock()
        var data = Data()
        var exceeded = false
        func append(_ part: Data, limit: Int) {
            lock.withLock { if data.count + part.count <= limit { data.append(part) } else { exceeded = true } }
        }
    }

    static func execute(node: String, cli: String, arguments: [String], environment: [String: String],
                        timeout: TimeInterval = 30) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: node)
        process.arguments = [cli, "remote"] + arguments
        process.environment = environment
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { throw RemoteAdminError.unavailable }
        try? out.fileHandleForWriting.close()
        try? err.fileHandleForWriting.close()
        let stdout = Capture(), stderr = Capture()
        let group = DispatchGroup()
        for (pipe, sink, limit) in [(out, stdout, 1_048_576), (err, stderr, 4096)] {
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
            throw RemoteAdminError.timeout
        }
        process.waitUntilExit()
        _ = group.wait(timeout: .now() + 2)
        guard process.terminationStatus == 0 else { throw classify(stderr.data) }
        guard !stdout.exceeded else { throw RemoteAdminError.invalid }
        return stdout.data
    }

    /// Only a few known sentences are recognised; the rest of the helper's text is dropped.
    static func classify(_ stderr: Data) -> RemoteAdminError {
        let text = String(decoding: stderr, as: UTF8.self)
        if text.contains("Usage: node helper/cli.js") { return .outdatedRuntime }
        if text.contains("already active") { return .busy }
        if text.contains("No accessible gui/") { return .noSession }
        return .failed
    }

    private func command(_ arguments: [String]) throws { _ = try run(arguments) }

    public func snapshot() throws -> RemoteSnapshot { try RemoteSnapshotParser.parse(try run(["snapshot"])) }

    /// Turning Remote on stores the setting and loads the separate gateway agent. If loading fails the setting is
    /// switched back off so the screen never claims something that is not running.
    public func enable() throws {
        try command(["enable"])
        do { try command(["install-agent"]) } catch {
            try? command(["disable"])
            throw error
        }
    }

    public func disable() throws {
        try command(["disable"])
        try command(["uninstall-agent"])
    }

    /// Best effort before app data is removed: stops the separate gateway agent so launchd does not keep restarting
    /// it against files that are about to disappear. Failures are ignored (Remote may never have been turned on).
    public func shutDownForRemoval() {
        try? command(["disable"])
        try? command(["uninstall-agent"])
    }

    /// Reloads the gateway, for example after a runtime update replaced the helper files it was started from.
    public func restartGateway() throws {
        try command(["uninstall-agent"])
        try command(["install-agent"])
    }

    public func startPairing() throws { try command(["pair-start"]) }
    public func cancelPairing() throws { try command(["pair-cancel"]) }

    public func approve(_ id: String) throws { try command(["approve", try Self.validId(id)]) }
    public func deny(_ id: String) throws { try command(["deny", try Self.validId(id)]) }
    public func forget(_ id: String) throws { try command(["forget", try Self.validId(id)]) }

    public func setLabel(target: String, label: String?) throws {
        guard target.range(of: "^[0-9a-f]{32}$", options: .regularExpression) != nil else { throw RemoteAdminError.invalid }
        let cleaned = label?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned == nil || cleaned!.isEmpty || (cleaned!.utf16.count <= 64 &&
              !cleaned!.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })) else { throw RemoteAdminError.invalid }
        try command(cleaned?.isEmpty == false ? ["label", target, cleaned!] : ["label", target])
    }

    private static func validId(_ id: String) throws -> String {
        guard id.range(of: "^[0-9a-f]{8}$", options: .regularExpression) != nil else { throw RemoteAdminError.invalid }
        return id
    }
}

/// Wording and state for the screen, kept out of the view so it can be tested.
public enum RemotePresentation {
    public enum Health: Equatable { case off, starting, waitingForTailscale, running, problem }

    public static func health(_ snapshot: RemoteSnapshot) -> Health {
        guard snapshot.enabled else { return .off }
        guard let gateway = snapshot.gateway else { return .starting }
        switch gateway.state {
        case "listening": return .running
        case "waiting-for-tailscale": return .waitingForTailscale
        case "disabled", "stopped": return .starting
        default: return .problem
        }
    }

    public static func statusText(_ snapshot: RemoteSnapshot) -> String {
        switch health(snapshot) {
        case .off: return "Remote is off. Nothing is listening and no device can connect."
        case .starting: return "Remote is on. The gateway is starting…"
        case .waitingForTailscale: return "Remote is on, but this Mac has no Tailscale address yet. Open Tailscale and sign in."
        case .running:
            let count = snapshot.gateway?.streams ?? 0
            return count == 0 ? "Remote is on and listening on your Tailscale network."
                : "Remote is on. \(count) device\(count == 1 ? " is" : "s are") connected now."
        case .problem: return "Remote is on, but the gateway reports a problem. Use Restart Remote."
        }
    }

    /// Whole seconds left, never negative.
    public static func secondsLeft(_ pairing: RemoteSnapshot.Pairing, now: Date = Date()) -> Int {
        max(0, Int(pairing.expiresAt.timeIntervalSince(now).rounded(.up)))
    }

    public static func countdown(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    public static func lastSeen(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "Not connected yet" }
        let seconds = Int(now.timeIntervalSince(date))
        if seconds < 60 { return "Connected just now" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return "Last seen " + formatter.localizedString(for: date, relativeTo: now)
    }

    public static func endpoint(_ snapshot: RemoteSnapshot) -> String? {
        guard let address = snapshot.gateway?.address ?? snapshot.tailscaleAddress else { return nil }
        return "\(address):\(snapshot.gateway?.port ?? snapshot.port)"
    }
}
