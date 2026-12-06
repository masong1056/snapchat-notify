import Foundation

/// Everything the app learns from the Go core is parsed here, strictly. Unexpected shapes are refused rather than shown.
public enum RemoteError: LocalizedError, Equatable {
    case coreMissing
    case invalid
    case timeout
    case message(String)

    public var errorDescription: String? {
        switch self {
        case .coreMissing: return "The listener program is missing from this copy of the app. Reinstall Snapchat Notify Remote."
        case .invalid: return "The listener returned something unexpected, so nothing was changed on screen."
        case .timeout: return "The listener took too long to answer."
        case .message(let text): return text
        }
    }
}

/// Shown wherever the app introduces itself, so nobody expects a Windows or Linux build yet. No dates are promised.
public func otherPlatformsNotice(version: String) -> String {
    "Windows and Linux: coming later (not available in \(version)). Snapchat Notify Remote is available for macOS only for now."
}

public let forwardableEvents = ["chat", "snap", "calling", "missed_call"]

public func eventTitle(_ event: String) -> String {
    switch event {
    case "chat": return "Chat"
    case "snap": return "Snap"
    case "calling": return "Call"
    case "missed_call": return "Missed call"
    default: return event
    }
}

private func clean(_ value: Any?, max: Int = 200) -> String? {
    guard let text = value as? String, text.utf16.count <= max,
          !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
    return text
}

public struct CoreStatus: Equatable, Sendable {
    public struct Person: Equatable, Sendable, Identifiable {
        public let id: String
        public let label: String
        public let enabled: Bool
    }
    public let paired: Bool
    public let server: String?
    public let serverFingerprint: String?
    public let nickname: String?
    public let reachable: Bool?
    public let problem: String?
    public let watcher: String?
    public let people: [Person]
    public let commandCount: Int
    public let version: String

    public static func parse(_ data: Data) throws -> CoreStatus {
        guard data.count <= 262_144, let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let paired = root["paired"] as? Bool, let version = clean(root["version"], max: 40) else { throw RemoteError.invalid }
        let count = (root["commands"] as? NSNumber)?.intValue ?? 0
        var people: [Person] = []
        if let list = root["people"] as? [[String: Any]] {
            guard list.count <= 50 else { throw RemoteError.invalid }
            for item in list {
                guard let id = item["id"] as? String, id.range(of: "^[0-9a-f]{32}$", options: .regularExpression) != nil,
                      let enabled = item["enabled"] as? Bool else { throw RemoteError.invalid }
                people.append(Person(id: id, label: clean(item["label"], max: 64) ?? "", enabled: enabled))
            }
        }
        return CoreStatus(paired: paired, server: clean(root["server"], max: 100), serverFingerprint: clean(root["serverFingerprint"], max: 80),
                          nickname: clean(root["nickname"], max: 100), reachable: root["reachable"] as? Bool,
                          problem: clean(root["problem"], max: 300), watcher: clean(root["watcher"], max: 40), people: people,
                          commandCount: max(0, count), version: version)
    }
}

public struct RemoteCommand: Equatable, Sendable, Identifiable {
    public let id: String
    public let label: String
    public let enabled: Bool
    public let eventTypes: [String]
    public let target: String
    public let mode: String          // exec | shell | shortcut
    public let detail: String        // what runs, for display only
    public let timeoutSec: Int
    public let cooldownSec: Int

    public static func parseList(_ data: Data) throws -> [RemoteCommand] {
        guard data.count <= 1_048_576 else { throw RemoteError.invalid }
        let object = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
        if object is NSNull { return [] }
        guard let list = object as? [[String: Any]], list.count <= 200 else { throw RemoteError.invalid }
        var seen = Set<String>()
        return try list.map { item in
            guard let id = clean(item["id"], max: 40), !id.isEmpty, seen.insert(id).inserted,
                  let label = clean(item["label"], max: 64), let enabled = item["enabled"] as? Bool,
                  let events = item["eventTypes"] as? [String], events.allSatisfy(forwardableEvents.contains),
                  let mode = item["mode"] as? String, ["exec", "shell", "shortcut"].contains(mode) else { throw RemoteError.invalid }
            let detail: String
            switch mode {
            case "exec": detail = clean(item["path"], max: 1024) ?? ""
            case "shell": detail = clean(item["shellLine"], max: 4096) ?? ""
            default: detail = clean(item["shortcut"], max: 200) ?? ""
            }
            return RemoteCommand(id: id, label: label, enabled: enabled, eventTypes: events, target: clean(item["target"], max: 32) ?? "",
                                 mode: mode, detail: detail, timeoutSec: (item["timeoutSec"] as? NSNumber)?.intValue ?? 0,
                                 cooldownSec: (item["cooldownSec"] as? NSNumber)?.intValue ?? 0)
        }
    }
}

/// A command the person is about to add. Only this app's own form produces one.
public struct CommandDraft: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case program(path: String, arguments: [String])
        case shortcut(String)
        case shell(String)
    }
    public var label: String
    public var events: [String]
    public var kind: Kind
    public var target: String
    public var timeoutSec: Int
    public var cooldownSec: Int

    public init(label: String, events: [String], kind: Kind, target: String = "", timeoutSec: Int = 30, cooldownSec: Int = 0) {
        self.label = label; self.events = events; self.kind = kind; self.target = target
        self.timeoutSec = timeoutSec; self.cooldownSec = cooldownSec
    }

    /// The Go core's own validation is the authority; this only stops obviously bad input before a program is started.
    public func arguments() throws -> [String] {
        let name = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.utf16.count <= 64, !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw RemoteError.message("Give the command a short name (up to 64 characters).")
        }
        guard !events.isEmpty, events.allSatisfy(forwardableEvents.contains) else {
            throw RemoteError.message("Choose at least one kind of activity.")
        }
        guard target.isEmpty || target.range(of: "^[0-9a-f]{32}$", options: .regularExpression) != nil else { throw RemoteError.invalid }
        guard (0...600).contains(timeoutSec), (0...86400).contains(cooldownSec) else {
            throw RemoteError.message("The time limit must be 0 to 600 seconds and the wait between runs 0 to 86400.")
        }
        var result = ["commands", "add", "--label", name, "--events", forwardableEvents.filter(events.contains).joined(separator: ",")]
        switch kind {
        case .program(let path, let args):
            guard path.hasPrefix("/"), !path.contains("\0"), !args.contains(where: { $0.contains("\0") }) else {
                throw RemoteError.message("Choose a program by its full path, starting with /.")
            }
            result += ["--path", path]
            for arg in args { result += ["--arg", arg] }
        case .shortcut(let shortcut):
            let trimmed = shortcut.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.utf16.count <= 200, !trimmed.contains("\0") else {
                throw RemoteError.message("Choose or enter the Shortcut's name.")
            }
            result += ["--shortcut", trimmed]
        case .shell(let line):
            guard !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !line.contains("\0") else {
                throw RemoteError.message("Enter the shell line to run.")
            }
            result += ["--shell", line]
        }
        if !target.isEmpty { result += ["--target", target] }
        result += ["--timeout", String(timeoutSec), "--cooldown", String(cooldownSec)]
        return result
    }
}

/// Just enough of the core's config.json to know whether this device is paired (no key, no commands).
public struct LocalPairing: Equatable, Sendable {
    public let server: String
    public let nickname: String

    public static func read(_ url: URL) -> LocalPairing? {
        guard let data = try? Data(contentsOf: url), data.count <= 1_048_576,
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let server = root["server"] as? [String: Any], let address = clean(server["address"], max: 100), !address.isEmpty else { return nil }
        return LocalPairing(server: address, nickname: clean(server["nickname"], max: 100) ?? "")
    }
}

public struct ListenerState: Equatable, Sendable {
    public let state: String
    public let detail: String?
    public let updatedAt: Date

    public static func parse(_ data: Data) -> ListenerState? {
        guard data.count <= 4096, let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let state = root["state"] as? String, state.range(of: "^[a-z-]{1,30}$", options: .regularExpression) != nil,
              let stamp = root["updatedAt"] as? String, let date = ISO8601DateFormatter().date(from: stamp) else { return nil }
        return ListenerState(state: state, detail: clean(root["detail"], max: 300), updatedAt: date)
    }
}

public struct ActivityEntry: Equatable, Sendable, Identifiable {
    public let id: Int
    public let time: Date
    public let command: String
    public let event: String
    public let result: String
    public let reason: String?

    /// Reads at most the last `limit` lines of the activity log; damaged lines are skipped.
    public static func parse(_ data: Data, limit: Int = 200) -> [ActivityEntry] {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        let lines = String(decoding: data.suffix(262_144), as: UTF8.self).split(separator: "\n").suffix(limit)
        var entries: [ActivityEntry] = []
        for (index, line) in lines.enumerated() {
            guard let root = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
                  let stamp = root["time"] as? String, let date = formatter.date(from: stamp) ?? plain.date(from: stamp),
                  let command = clean(root["command"], max: 64), let event = clean(root["event"], max: 40),
                  let result = clean(root["result"], max: 20) else { continue }
            entries.append(ActivityEntry(id: index, time: date, command: command, event: event, result: result,
                                         reason: clean(root["reason"], max: 200)))
        }
        return entries.reversed()
    }
}

/// Plain wording for the listener's state.
public enum ConnectionPresentation {
    public enum Tone: Equatable { case good, working, problem, idle }

    public static func describe(_ state: ListenerState?, agentRunning: Bool, paired: Bool) -> (text: String, tone: Tone) {
        guard paired else { return ("Not paired with a server yet.", .idle) }
        guard agentRunning else { return ("Not listening. Turn on “Listen in the background” to start.", .idle) }
        guard let state else { return ("Starting…", .working) }
        switch state.state {
        case "connected": return ("Connected. Waiting for activity.", .good)
        case "connecting": return ("Connecting…", .working)
        case "reconnecting": return (state.detail ?? "Reconnecting…", .working)
        case "unreachable": return (state.detail ?? "Cannot reach the server.", .problem)
        case "update-needed": return (state.detail ?? "An update is needed.", .problem)
        case "removed": return (state.detail ?? "This device was removed by the server owner.", .problem)
        case "rejected": return (state.detail ?? "The server does not recognise this device.", .problem)
        case "certificate-changed": return (state.detail ?? "The server's certificate changed.", .problem)
        case "stopped": return ("Starting…", .working)
        default: return ("Working…", .working)
        }
    }
}

public enum Tailscale {
    /// Tailscale uses 100.64.0.0/10 for device addresses.
    public static func isTailscaleAddress(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false).compactMap { Int($0) }
        guard parts.count == 4, text.split(separator: ".").count == 4, parts.allSatisfy({ (0...255).contains($0) }) else { return false }
        return parts[0] == 100 && (64...127).contains(parts[1])
    }

    /// True when this Mac has a Tailscale-style address on any interface (so Tailscale looks connected).
    public static func localAddress() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            guard let address = entry.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else { continue }
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                let text = String(cString: buffer)
                if isTailscaleAddress(text) { return text }
            }
        }
        return nil
    }

    public static func appInstalled(fileManager: FileManager = .default) -> Bool {
        fileManager.fileExists(atPath: "/Applications/Tailscale.app")
    }
}

public enum Input {
    /// host:port where host is an IPv4 address or a Tailscale name; a missing port means the default.
    public static func serverAddress(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 120 else { return nil }
        let pieces = trimmed.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard pieces.count <= 2, !pieces[0].isEmpty,
              pieces[0].range(of: "^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$", options: .regularExpression) != nil else { return nil }
        if pieces.count == 2 {
            guard let port = Int(pieces[1]), (1024...65535).contains(port) else { return nil }
            return "\(pieces[0]):\(port)"
        }
        return "\(pieces[0]):47631"
    }

    public static func pairingCode(_ text: String) -> String? {
        let upper = text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let compact = upper.replacingOccurrences(of: "-", with: "")
        guard compact.count == 8, compact.range(of: "^[ABCDEFGHJKMNPQRSTUVWXYZ2-9]{8}$", options: .regularExpression) != nil else { return nil }
        return "\(compact.prefix(4))-\(compact.suffix(4))"
    }

    /// At least 12 hex characters, as the server shows them (spaces allowed).
    public static func fingerprint(_ text: String) -> String? {
        let compact = text.lowercased().filter { !$0.isWhitespace && $0 != ":" }
        guard compact.count >= 12, compact.count <= 64, compact.range(of: "^[0-9a-f]+$", options: .regularExpression) != nil else { return nil }
        return String(compact)
    }
}
