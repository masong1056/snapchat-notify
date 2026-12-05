import Foundation

/// Warn-only check for a legacy script that runs on detection. It never blocks and never exposes the path.
public enum ScriptSafety {
    public static func warning(for script: String, uid: uid_t = getuid()) -> String? {
        let path = script.trimmingCharacters(in: .whitespacesAndNewlines)
        guard path.hasPrefix("/") else { return nil }
        var file = stat()
        guard stat(path, &file) == 0 else {
            return "The older script could not be found, so it cannot run."
        }
        let parent = (path as NSString).deletingLastPathComponent
        var folder = stat()
        let folderExposed = stat(parent, &folder) == 0 && folder.st_mode & 0o022 != 0 && folder.st_mode & 0o1000 == 0
        let owner = file.st_uid == uid || file.st_uid == 0
        if !owner || file.st_mode & 0o022 != 0 || folderExposed {
            return "The older script can be changed by other users or apps on this Mac. Since it runs automatically, restrict who can change it, or choose a Shortcut instead."
        }
        return nil
    }
}
