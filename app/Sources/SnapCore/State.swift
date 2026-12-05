import Foundation
import Darwin

public enum Level: String {
    case healthy = "Healthy", degraded = "Degraded", down = "Down", unknown = "Unknown", unverified = "Unverified"
}

public enum Availability {
    case available, unavailable, unknown
}

public struct AgentStates {
    public let chrome: Availability
    public let watcher: Availability

    public init(chrome: Availability, watcher: Availability) {
        self.chrome = chrome
        self.watcher = watcher
    }
}

public struct Signal {
    public let level: Level
    public let detail: String
    public let label: String

    public init(_ level: Level, _ detail: String, label: String? = nil) {
        self.level = level
        self.detail = detail
        self.label = label ?? level.rawValue
    }
}

public struct MonitorState: Decodable {
    public struct AlertTimes: Decodable {
        public let down: Int64
        public let recovered: Int64
    }
    public let version: Int
    public let state: String
    public let reason: String
    public let updatedAt: String
    public let lastHealthyAt: String?
    public let gapStartedAt: String?
    public let lastGapDurationMs: Int64?
    public let downReported: Bool
    public let lastAlert: AlertTimes

    enum CodingKeys: String, CodingKey {
        case version, state, reason
        case updatedAt = "updated_at", lastHealthyAt = "last_healthy_at"
        case gapStartedAt = "gap_started_at", lastGapDurationMs = "last_gap_duration_ms"
        case downReported = "down_reported", lastAlert = "last_alert"
    }
}

public struct Status {
    public let overall: Signal
    public let watcher: Signal
    public let chrome: Signal
    public let page: Signal
    public let recovery: Signal
    public let agents: AgentStates
    public let targetConfigured: Bool?
    public let updatedAt: Date?
    public let lastHealthyAt: Date?
    public let gapStartedAt: Date?
    public let gapDuration: TimeInterval?
    public let lastGapDuration: TimeInterval?
    public let gapReason: String
    public let diagnostics: [String]
    public var targetCount: Int? = nil
    public var setupReady: Bool = false
}

public func parseDate(_ value: String) -> Date? {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.date(from: value)
}

private struct Configuration: Decodable {
    struct Monitor: Decodable { let gapSeconds: Int? }
    struct Target: Decodable { let uuid: String; let enabled: Bool? }
    let targetUuid: String?
    let targetName: String?
    let confirmedTargetUuid: String?
    let targets: [Target]?
    let monitor: Monitor?
}

private struct Lock: Decodable { let pid: Int32 }

public struct StateReader {
    public init() {}

    public static func processLiveness(_ pid: Int32) -> Availability {
        guard pid > 0 else { return .unknown }
        if Darwin.kill(pid, 0) == 0 || errno == EPERM { return .available }
        return errno == ESRCH ? .unavailable : .unknown
    }

    public func read(checkout: URL, agents: AgentStates, endpoint: Availability,
                     now: Date = Date(), pidCheck: (Int32) -> Availability = StateReader.processLiveness) -> Status {
        let helper = checkout.appendingPathComponent("helper", isDirectory: true)
        let data = helper.appendingPathComponent("data", isDirectory: true)
        var diagnostics: [String] = []
        let config: Configuration?
        do {
            config = try JSONDecoder().decode(Configuration.self, from: Data(contentsOf: helper.appendingPathComponent("config.json")))
            if let seconds = config?.monitor?.gapSeconds, !(1...86400).contains(seconds) {
                diagnostics.append("Monitor threshold is invalid.")
            }
        } catch {
            config = nil
            diagnostics.append("Configuration is missing or unreadable.")
        }
        let targetConfigured: Bool?
        var targetCount: Int?
        if let config {
            let uuid = (config.targetUuid ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let name = (config.targetName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if let targets = config.targets {
                if config.targetUuid != nil || config.targetName != nil || config.confirmedTargetUuid != nil ||
                    targets.count > 10 || targets.contains(where: { UUID(uuidString: $0.uuid) == nil }) ||
                    Set(targets.map { $0.uuid.lowercased() }).count != targets.count {
                    targetConfigured = nil
                    diagnostics.append("Configured targets are invalid.")
                } else {
                    let count = targets.filter { $0.enabled ?? true }.count
                    targetCount = count
                    targetConfigured = count > 0
                }
            } else if !uuid.isEmpty && UUID(uuidString: uuid) == nil {
                targetConfigured = nil
                diagnostics.append("Configured target is invalid.")
            } else {
                targetConfigured = !uuid.isEmpty || !name.isEmpty
                targetCount = targetConfigured == true ? 1 : 0
            }
        } else { targetConfigured = nil }
        let threshold: Int?
        if let config {
            let value = config.monitor?.gapSeconds ?? 120
            threshold = (1...86400).contains(value) ? value : nil
        } else {
            threshold = nil
        }
        let running: Availability
        do {
            let lock = try JSONDecoder().decode(Lock.self, from: Data(contentsOf: data.appendingPathComponent("watch.lock")))
            running = pidCheck(lock.pid)
        } catch {
            let file = data.appendingPathComponent("watch.lock")
            if !FileManager.default.fileExists(atPath: file.path) {
                running = .unavailable
            } else {
                running = .unknown
                diagnostics.append("Watcher lock is unreadable or invalid.")
            }
        }
        var state: MonitorState?
        do {
            let decoded = try JSONDecoder().decode(MonitorState.self, from: Data(contentsOf: data.appendingPathComponent("monitor-state.json")))
            let validState = ["healthy", "degraded", "down"].contains(decoded.state)
            let validReason = ["none", "debug-port-unreachable", "page-missing", "page-unattached",
                               "watcher-stopped", "watcher-unresponsive"].contains(decoded.reason)
            let consistent = decoded.state == "healthy" ?
                decoded.reason == "none" && decoded.gapStartedAt == nil :
                decoded.reason != "none" && decoded.gapStartedAt != nil
            guard decoded.version == 1, validState, validReason, consistent, parseDate(decoded.updatedAt) != nil,
                  decoded.lastHealthyAt.map({ parseDate($0) != nil }) ?? true,
                  decoded.gapStartedAt.map({ parseDate($0) != nil }) ?? true,
                  decoded.lastGapDurationMs.map({ $0 >= 0 }) ?? true,
                  decoded.lastAlert.down >= 0, decoded.lastAlert.recovered >= 0 else {
                throw ReaderError.invalidState
            }
            state = decoded
        } catch {
            state = nil
            diagnostics.append("Monitor state is missing, invalid, or unreadable.")
        }
        var result = classify(state: state, running: running, agents: agents, endpoint: endpoint, threshold: threshold,
                              targetConfigured: targetConfigured, diagnostics: diagnostics, now: now)
        result.targetCount = targetCount
        return result
    }
}

public enum ReaderError: Error { case invalidState }

public func classify(state: MonitorState?, running: Availability, agents: AgentStates, endpoint: Availability,
                     threshold: Int?, targetConfigured: Bool?, diagnostics: [String] = [], now: Date = Date()) -> Status {
    let updated = state.flatMap { parseDate($0.updatedAt) }
    let lastHealthy = state?.lastHealthyAt.flatMap(parseDate)
    let age = updated.map { now.timeIntervalSince($0) }
    let future = age.map { $0 < -5 } ?? false
    let stale = age.map { $0 > 20 } ?? true
    let start = state?.gapStartedAt.flatMap(parseDate) ?? ((stale || running == .unavailable) ? updated : nil)
    let gap = start.map { max(0, now.timeIntervalSince($0)) }
    let lastGap = state?.lastGapDurationMs.map { Double($0) / 1000 }

    let watcher: Signal
    if running == .unavailable { watcher = Signal(.down, "Watcher PID is not running") }
    else if running == .unknown { watcher = Signal(.unknown, "Watcher PID cannot be checked") }
    else if state == nil || future { watcher = Signal(.unknown, "Heartbeat unavailable or invalid") }
    else if stale { watcher = Signal(.degraded, "Heartbeat is stale; PID identity is not verified") }
    else { watcher = Signal(.unverified, "PID is live; process identity is not verified", label: "Running (heartbeat recent)") }

    let chrome: Signal
    switch endpoint {
    case .available: chrome = Signal(.unverified, "Loopback debugging endpoint responded", label: "Reachable")
    case .unavailable: chrome = Signal(.down, "Loopback debugging endpoint unreachable")
    case .unknown: chrome = Signal(.unknown, "Loopback debugging endpoint could not be verified")
    }
    let recovery: Signal
    if agents.chrome == .unavailable || agents.watcher == .unavailable {
        recovery = Signal(.degraded, "One or both agents are not loaded")
    } else if agents.chrome == .unknown || agents.watcher == .unknown {
        recovery = Signal(.unknown, "Agent status could not be verified")
    } else {
        recovery = Signal(.unverified, "Both agents are loaded; restart policy is not verified", label: "Agents loaded")
    }

    let page: Signal
    if running != .available || state == nil || stale || future || endpoint != .available {
        page = Signal(.unknown, "Page attachment cannot currently be verified")
    } else if state?.reason == "page-missing" {
        page = Signal(.down, "Snapchat Web page missing or redirected")
    } else if state?.reason == "page-unattached" {
        page = Signal(.degraded, "Page not attached or hook unavailable")
    } else if state?.state == "healthy" && state?.reason == "none" {
        page = Signal(.unverified, "Sign-in is unknown", label: "Attached (reported by watcher)")
    } else {
        page = Signal(.unknown, "Page attachment cannot currently be verified")
    }

    func overallSignal(target: Bool?) -> Signal {
        if running == .unavailable { return Signal(.down, "Watcher is not running") }
        if running == .unknown || state == nil || threshold == nil || future || target == nil {
            return Signal(.unknown, "Insufficient evidence to assess monitoring")
        }
        if stale {
            if let threshold, let gap, gap >= Double(threshold) {
                return Signal(.down, "Watcher heartbeat is stale")
            }
            return Signal(.degraded, "Watcher heartbeat is stale")
        }
        if state?.state == "down" { return Signal(.down, "The watcher reports a monitoring gap") }
        if state?.state == "degraded" || endpoint == .unavailable || recovery.level == .degraded || target == false {
            return Signal(.degraded, "Monitoring or automatic recovery needs attention")
        }
        if endpoint == .unknown || recovery.level == .unknown {
            return Signal(.unknown, "A required component could not be verified")
        }
        return Signal(.healthy, "Recent watcher and endpoint checks; delivery is unverified")
    }
    let overall = overallSignal(target: targetConfigured)
    let reason: String
    if running == .unavailable { reason = "Watcher stopped" }
    else if stale { reason = "Watcher heartbeat is stale" }
    else {
        switch state?.reason {
        case "none": reason = "None reported"
        case "debug-port-unreachable": reason = "Chrome debug port unreachable"
        case "page-missing": reason = "Snapchat Web page missing or redirected"
        case "page-unattached": reason = "Snapchat Web page not attached"
        case "watcher-stopped": reason = "Watcher stopped"
        case "watcher-unresponsive": reason = "Watcher heartbeat was delayed"
        default: reason = "Unknown"
        }
    }
    var status = Status(overall: overall, watcher: watcher, chrome: chrome, page: page, recovery: recovery, agents: agents,
                        targetConfigured: targetConfigured, updatedAt: updated, lastHealthyAt: lastHealthy,
                        gapStartedAt: start, gapDuration: gap, lastGapDuration: lastGap,
                        gapReason: reason, diagnostics: diagnostics)
    status.setupReady = overallSignal(target: targetConfigured == false ? true : targetConfigured).level == .healthy
    return status
}
