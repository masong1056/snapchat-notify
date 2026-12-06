import Foundation
import Darwin

public enum ChromeListenerVerdict: Equatable {
    case verified
    /// The process has our dedicated profile and debugging port, but its executable no longer resolves to the
    /// installed Chrome path. This is what a running Chrome looks like after Chrome updated itself on disk.
    case updatedWhileRunning
    case wrongExecutable
    case wrongProfile
}

public enum ChromeListenerIdentity {
    public static let executable = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
    public static let updatedWhileRunningMessage =
        "Chrome was updated on disk while it was running, so the running copy is not the installed one. Choose Restart in Settings to restart Chrome, then try again."

    /// Only an exact executable path plus the exact port and dedicated profile verifies. A listener whose path
    /// differs is reported as `updatedWhileRunning` only for the old-binary case (path unreadable or still a
    /// Chrome executable) with the dedicated profile and port, and the installed Chrome still present. Callers
    /// that treat that as acceptable must verify the identity strictly again once Chrome has been restarted.
    public static func verdict(path: String?, arguments: [String], profile: String,
                               installedChromeExists: Bool) -> ChromeListenerVerdict {
        let dedicated = arguments.contains("--remote-debugging-port=9222")
            && arguments.contains("--user-data-dir=\(profile)")
        if path == executable { return dedicated ? .verified : .wrongProfile }
        let oldBinary = path == nil || path?.hasSuffix("/Contents/MacOS/Google Chrome") == true
        if dedicated && oldBinary && installedChromeExists { return .updatedWhileRunning }
        return .wrongExecutable
    }

    public static func inspect(pid: Int32, profile: String) throws -> ChromeListenerVerdict {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let path = proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : nil
        let arguments = try processArguments(pid)
        return verdict(path: path, arguments: arguments, profile: profile,
                       installedChromeExists: FileManager.default.isExecutableFile(atPath: executable))
    }

    static func processArguments(_ pid: Int32) throws -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0, size > 4, size < 1_048_576 else {
            throw ControlError.unavailable("Cannot verify Chrome process arguments.")
        }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &size, nil, 0) == 0 else {
            throw ControlError.unavailable("Cannot verify Chrome process arguments.")
        }
        let argc = buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        guard argc > 0 && argc < 10000 else { throw ControlError.unavailable("Invalid Chrome process arguments.") }
        var cursor = MemoryLayout<Int32>.size
        while cursor < size && buffer[cursor] != 0 { cursor += 1 }
        while cursor < size && buffer[cursor] == 0 { cursor += 1 }
        var args: [String] = []
        while cursor < size && args.count < Int(argc) {
            let start = cursor
            while cursor < size && buffer[cursor] != 0 { cursor += 1 }
            guard cursor < size, let arg = String(bytes: buffer[start..<cursor], encoding: .utf8) else {
                throw ControlError.unavailable("Invalid Chrome process arguments.")
            }
            args.append(arg)
            cursor += 1
        }
        guard args.count == Int(argc) else { throw ControlError.unavailable("Incomplete Chrome process arguments.") }
        return args
    }
}

public extension ControlError {
    var isChromeUpdatedWhileRunning: Bool {
        if case .unavailable(let message) = self { return message == ChromeListenerIdentity.updatedWhileRunningMessage }
        return false
    }
}
