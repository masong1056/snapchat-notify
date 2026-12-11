import Foundation
import Darwin

/// Chrome cache folders that can be moved aside when the Snapchat tab keeps crashing ("Aw, Snap! Error code: 5").
/// Only these names are ever touched. Cookies, Local Storage and everything else that holds sign-in stay in place.
/// The same list lives in helper/browser-recovery.js.
public enum BrowserCacheBackup {
    public static let names = ["Service Worker", "GPUCache", "Code Cache", "Cache", "GrShaderCache", "ShaderCache"]
    public static let parents = ["Default", "."]

    private static func isRealDirectory(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
    }

    /// Moves the cache folders of the managed Chrome profile into `cache-backups/<timestamp>` inside `root`.
    /// Folders already moved are put back if a later move fails. Nothing is deleted. Returns how many folders moved.
    @discardableResult
    public static func move(root: URL, now: Date = Date()) throws -> Int {
        let fileManager = FileManager.default
        let profile = root.appendingPathComponent("chrome-profile")
        guard isRealDirectory(root), isRealDirectory(profile) else { throw ControlError.unavailable("The browser profile was not found.") }
        var plan: [(URL, String, String)] = []
        for parent in parents {
            for name in names {
                let source = parent == "." ? profile.appendingPathComponent(name) :
                    profile.appendingPathComponent(parent).appendingPathComponent(name)
                if isRealDirectory(source) { plan.append((source, parent == "." ? "profile" : parent, name)) }
            }
        }
        if plan.isEmpty { return 0 }
        let backups = root.appendingPathComponent("cache-backups")
        if !fileManager.fileExists(atPath: backups.path) {
            try fileManager.createDirectory(at: backups, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
        guard isRealDirectory(backups) else { throw ControlError.unavailable("The backup folder is not a safe directory.") }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let base = formatter.string(from: now)
        var folder = backups.appendingPathComponent(base)
        var counter = 2
        while fileManager.fileExists(atPath: folder.path) {
            folder = backups.appendingPathComponent("\(base)-\(counter)")
            counter += 1
        }
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var done: [(URL, URL)] = []
        do {
            for item in plan {
                let group = folder.appendingPathComponent(item.1)
                if !fileManager.fileExists(atPath: group.path) {
                    try fileManager.createDirectory(at: group, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                }
                let target = group.appendingPathComponent(item.2)
                try fileManager.moveItem(at: item.0, to: target)
                done.append((item.0, target))
            }
        } catch {
            for item in done.reversed() where !fileManager.fileExists(atPath: item.0.path) {
                try? fileManager.moveItem(at: item.1, to: item.0)
            }
            throw ControlError.failed("Could not move the browser caches. Nothing was deleted.")
        }
        return plan.count
    }
}

public enum BrowserRecoveryKind: Equatable {
    case recovered
    case failed
}

/// What the Overview says about an automatic browser crash recovery done by the watcher
/// (`helper/data/browser-recovery.json`, written by helper/browser-recovery.js).
public struct BrowserRecoveryNotice: Equatable {
    public let kind: BrowserRecoveryKind
    public let message: String
    public let signature: String

    static let codes: Set<String> = ["ok", "not-managed", "not-owned", "stop-failed", "still-running",
                                     "move-failed", "start-failed", "rate-limited"]
    static let maximumAge: TimeInterval = 7 * 24 * 3600

    public static func read(dataDirectory: URL, now: Date = Date()) -> BrowserRecoveryNotice? {
        let file = dataDirectory.appendingPathComponent("browser-recovery.json")
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var metadata = stat()
        guard fstat(fd, &metadata) == 0, (metadata.st_mode & S_IFMT) == S_IFREG, metadata.st_size <= 4096,
              let data = try? handle.readToEnd(),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              Set(object.keys) == Set(["version", "status", "code", "at", "moved", "attempts"]),
              let status = object["status"] as? String, let code = object["code"] as? String,
              status == "recovered" || status == "failed", codes.contains(code),
              let version = integer(object["version"]), version == 1,
              let at = integer(object["at"]), integer(object["moved"]) != nil else { return nil }
        let seconds = Double(at) / 1000
        let age = now.timeIntervalSince1970 - seconds
        guard age >= -60, age <= maximumAge else { return nil }
        if status == "recovered" {
            return BrowserRecoveryNotice(
                kind: .recovered,
                message: "Snapchat tab crashed (Error 5) - recovered. Browser caches were moved to a backup and Chrome restarted. You stayed signed in.",
                signature: "recovered|\(at)")
        }
        let text: String
        if code == "rate-limited" {
            text = "Snapchat tab keeps crashing (Error 5). Automatic recovery is paused to avoid a loop. Try Clear browser cache in Advanced."
        } else {
            text = "Snapchat tab crashed (Error 5) and automatic recovery did not complete. Try Restart, or Clear browser cache in Advanced."
        }
        return BrowserRecoveryNotice(kind: .failed, message: text, signature: "failed|\(code)|\(at)")
    }

    private static func integer(_ value: Any?) -> Int64? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue >= 0, number.doubleValue <= 9_007_199_254_740_991,
              number.doubleValue.rounded() == number.doubleValue else { return nil }
        return number.int64Value
    }
}
