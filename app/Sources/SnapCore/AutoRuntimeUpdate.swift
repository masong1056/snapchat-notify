import Foundation
import Darwin
import CryptoKit

/// What the automatic runtime update did on one check.
public enum AutoRuntimeOutcome: Equatable {
    /// The installed runtime already matches the bundled one.
    case upToDate
    /// Nothing to do and nothing will change on a later check (already tried, or an older app).
    case notNeeded
    /// The setup is not in a state where an update is safe right now; a later check may try again.
    case notReady
    case updated
    case failed(rolledBack: Bool)
}

/// One small record, kept next to the managed runtime. It holds only the app build, a runtime digest, an outcome
/// word and a time: no paths, names or configuration.
struct AutoRuntimeRecord {
    var present = false
    var appBuild = 0
    var appVersion = ""
    var target = ""
    var outcome = ""
    var at: Int64 = 0
}

struct AutoRuntimeStateStore {
    let root: URL
    static let outcomes: Set<String> = ["current", "attempting", "updated", "failed", "recovery"]
    private var file: URL { root.appendingPathComponent("auto-runtime-update.json") }

    func read() -> AutoRuntimeRecord {
        var record = AutoRuntimeRecord()
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return record }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var metadata = stat()
        guard fstat(fd, &metadata) == 0, (metadata.st_mode & S_IFMT) == S_IFREG, metadata.st_size <= 4096,
              let data = try? handle.readToEnd(),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              Set(object.keys) == Set(["version", "appBuild", "appVersion", "target", "outcome", "at"]),
              (object["version"] as? NSNumber)?.intValue == 1,
              let build = (object["appBuild"] as? NSNumber)?.intValue, build > 0,
              let appVersion = object["appVersion"] as? String, AutoRuntimeUpdater.validVersion(appVersion),
              let target = object["target"] as? String,
              target.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
              let outcome = object["outcome"] as? String, Self.outcomes.contains(outcome),
              let at = (object["at"] as? NSNumber)?.int64Value, at >= 0 else { return record }
        record.present = true
        record.appBuild = build
        record.appVersion = appVersion
        record.target = target
        record.outcome = outcome
        record.at = at
        return record
    }

    @discardableResult
    func write(appBuild: Int, appVersion: String, target: String, outcome: String, now: Date) -> Bool {
        let object: [String: Any] = ["version": 1, "appBuild": appBuild, "appVersion": appVersion, "target": target,
                                     "outcome": outcome, "at": Int64(now.timeIntervalSince1970 * 1000)]
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return false }
        let temporary = root.appendingPathComponent(".auto-runtime-\(UUID().uuidString)")
        let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        var closed = false
        defer { if !closed { close(fd) }; unlink(temporary.path) }
        let written = data.withUnsafeBytes { bytes -> Bool in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                guard count > 0 else { return false }
                offset += count
            }
            return true
        }
        guard written, fchmod(fd, 0o600) == 0, fsync(fd) == 0 else { return false }
        close(fd); closed = true
        return rename(temporary.path, file.path) == 0
    }
}

/// Applies the bundled runtime by itself, once, the first time a new app build runs against an older installed
/// runtime. It uses the same service, and so the same backup, validation, swap, health check and rollback, as the
/// manual **Preview runtime update…**. It never touches settings, sign-in, the Chrome profile or the Keychain.
public struct AutoRuntimeUpdater {
    public let service: RuntimeUpdateService
    public let appBuild: Int
    public let appVersion: String
    public let now: () -> Date

    public init(service: RuntimeUpdateService, appBuild: Int, appVersion: String, now: @escaping () -> Date = { Date() }) {
        self.service = service
        self.appBuild = appBuild
        self.appVersion = appVersion
        self.now = now
    }

    static func validVersion(_ value: String) -> Bool {
        value.range(of: "^[0-9]{1,4}(\\.[0-9]{1,4}){0,3}$", options: .regularExpression) != nil
    }

    static func manifestDigest(_ runtime: URL) -> String? {
        let manifest = runtime.appendingPathComponent("manifest.json")
        var metadata = stat()
        guard lstat(manifest.path, &metadata) == 0, (metadata.st_mode & S_IFMT) == S_IFREG,
              metadata.st_size <= 1_048_576, let data = try? Data(contentsOf: manifest) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// A cheap yes/no that only reads two small manifest files: would an automatic update apply right now, judged
    /// by the version and digest rules alone (the live health and setup gates are checked by the update itself)?
    /// Used to decide whether the "Finalizing update" screen is needed at all.
    public func needsUpdate(bundled: URL) -> Bool {
        guard appBuild > 0, Self.validVersion(appVersion),
              let installed = Self.manifestDigest(service.root.appendingPathComponent("runtime")),
              let target = Self.manifestDigest(bundled), installed != target else { return false }
        let record = AutoRuntimeStateStore(root: service.root).read()
        if record.present && (record.appBuild > appBuild || record.target == target) { return false }
        return true
    }

    /// At most one automatic attempt is made per bundled runtime. After a failed attempt (rolled back) nothing is
    /// retried automatically; the manual button stays available.
    public func run(bundled: URL) -> AutoRuntimeOutcome { evaluate(bundled: bundled).outcome }

    /// Same as `run`, plus a short plain-language reason (no paths, names or secrets) for Diagnostics, so a skipped
    /// or waiting check can be told apart from one that never ran.
    public func evaluate(bundled: URL) -> AutoRuntimeReport {
        guard appBuild > 0, Self.validVersion(appVersion) else {
            return AutoRuntimeReport(.notReady, "Waiting: this app build has no readable version number.")
        }
        guard let installed = Self.manifestDigest(service.root.appendingPathComponent("runtime")) else {
            return AutoRuntimeReport(.notReady, "Waiting: the installed helper has no readable manifest.")
        }
        guard let target = Self.manifestDigest(bundled) else {
            return AutoRuntimeReport(.notReady, "Waiting: this app's bundled helper has no readable manifest.")
        }
        let store = AutoRuntimeStateStore(root: service.root)
        let record = store.read()
        if record.present && record.appBuild > appBuild {
            return AutoRuntimeReport(.notNeeded, "Skipped: a newer app build already handled this install, so this older build leaves the helper alone.")
        }
        if installed == target {
            if !record.present || record.target != target {
                store.write(appBuild: appBuild, appVersion: appVersion, target: target, outcome: "current", now: now())
            }
            return AutoRuntimeReport(.upToDate, "Up to date: the installed helper already matches this app's bundled helper.")
        }
        if record.present && record.target == target {
            return AutoRuntimeReport(.notNeeded, "Skipped: an automatic update to this bundled helper was already attempted (\(record.outcome)) and is not retried by itself. Use Preview runtime update… to try again.")
        }
        let preview: RuntimeUpdatePreview
        do { preview = try service.preview(bundled: bundled) }
        catch { return AutoRuntimeReport(.notReady, "Waiting: \(Self.publicReason(error))") }
        guard preview.targetSchema >= preview.originalSchema else {
            return AutoRuntimeReport(.notNeeded, "Skipped: the bundled helper uses an older history format than the installed one.")
        }
        guard service.isHealthy() else {
            return AutoRuntimeReport(.notReady, "Waiting: monitoring has not reported a verified healthy state yet; it will check again.",
                                     waitable: true)
        }
        // Starting or restarting the agents is still in flight right after the app launches, and launchd refuses to
        // stop an agent in that state. Wait until they have settled; this does not use up the one attempt.
        guard service.agentsAreStable() else {
            return AutoRuntimeReport(.notReady, "Waiting: the background agents are still starting or restarting; it will check again.",
                                     waitable: true)
        }
        // Written before the attempt so that nothing, not even a crash, can make the same update loop.
        guard store.write(appBuild: appBuild, appVersion: appVersion, target: target, outcome: "attempting", now: now()) else {
            return AutoRuntimeReport(.notReady, "Waiting: the attempt could not be recorded, so nothing was changed.")
        }
        do {
            try service.update(bundled: bundled, approved: preview)
        } catch {
            let pending = ((try? service.journal())?.state ?? "") == "pending"
            store.write(appBuild: appBuild, appVersion: appVersion, target: target,
                        outcome: pending ? "recovery" : "failed", now: now())
            // Failures before anything was changed are not recorded by the service, so they are described here.
            let detail = service.progress.failure
                ?? UpdateFailureDetail(stage: service.progress.stageTitle.lowercased(), category: UpdateFailureDetail.category(of: error))
            return AutoRuntimeReport(.failed(rolledBack: !pending), pending
                ? "Failed: the update was interrupted \(detail.summary); it needs Recover runtime update."
                : "Failed: the update was rolled back \(detail.summary).", detail: detail.summary)
        }
        store.write(appBuild: appBuild, appVersion: appVersion, target: target, outcome: "updated", now: now())
        service.progress.finish()
        return AutoRuntimeReport(.updated, "Updated: the bundled helper was applied.")
    }

    /// Only the app's own fixed refusal messages are shown; anything else is reduced to a generic sentence.
    static func publicReason(_ error: Error) -> String {
        error is MigrationError || error is ControlError || error is RuntimeError || error is HistoryBackupError
            ? error.localizedDescription : "A local file or command operation failed."
    }
}

public struct AutoRuntimeReport: Equatable {
    public let outcome: AutoRuntimeOutcome
    public let reason: String
    /// True only for "monitoring is not healthy yet", which a short wait can fix. Refusals such as an unfinished
    /// setup are not waited for.
    public let waitable: Bool
    /// For a failed update: where it stopped and why, in fixed words (no paths or names). Empty otherwise.
    public let detail: String
    init(_ outcome: AutoRuntimeOutcome, _ reason: String, waitable: Bool = false, detail: String = "") {
        self.outcome = outcome
        self.reason = reason
        self.waitable = waitable
        self.detail = detail
    }
}

public enum AutoRuntimeNoticeKind { case updated, failed }

public struct AutoRuntimeNotice: Equatable {
    public let kind: AutoRuntimeNoticeKind
    public let message: String
    public let signature: String

    static let maximumAge: TimeInterval = 7 * 24 * 3600

    /// The notice belongs to the running build only, and a failure is hidden once the installed runtime matches
    /// the one that failed (for example after a successful manual update).
    public static func read(root: URL, appBuild: Int, now: Date = Date()) -> AutoRuntimeNotice? {
        let record = AutoRuntimeStateStore(root: root).read()
        guard record.present, record.appBuild == appBuild else { return nil }
        let age = now.timeIntervalSince1970 - Double(record.at) / 1000
        guard age >= -60, age <= maximumAge else { return nil }
        let installed = AutoRuntimeUpdater.manifestDigest(root.appendingPathComponent("runtime"))
        let matches = installed == record.target
        switch record.outcome {
        case "updated" where matches:
            return AutoRuntimeNotice(kind: .updated,
                message: "Updated background helper to \(record.appVersion). Monitoring restarted by itself; your settings and sign-in were not changed.",
                signature: "updated|\(record.at)")
        case "failed" where !matches:
            return AutoRuntimeNotice(kind: .failed,
                message: "The automatic background helper update to \(record.appVersion) did not complete. The previous helper was restored and monitoring continues. It will not be retried by itself; use Preview runtime update… in Advanced > Diagnostics to try again.",
                signature: "failed|\(record.at)")
        case "recovery" where !matches:
            return AutoRuntimeNotice(kind: .failed,
                message: "The automatic background helper update to \(record.appVersion) was interrupted. Use Recover runtime update in Advanced > Diagnostics; backups were kept.",
                signature: "recovery|\(record.at)")
        default:
            return nil
        }
    }
}
