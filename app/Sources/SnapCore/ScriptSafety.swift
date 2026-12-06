import Foundation

/// Warn-only check for a script that runs on detection. It never exposes the path. The helper refuses to run an action script that fails the same checks.
public enum ScriptSafety {
    public static func warning(for script: String, uid: uid_t = getuid()) -> String? {
        let path = script.trimmingCharacters(in: .whitespacesAndNewlines)
        guard path.hasPrefix("/") else { return nil }
        var file = stat()
        guard stat(path, &file) == 0 else {
            return "The script could not be found, so it cannot run."
        }
        if file.st_mode & S_IFMT != S_IFREG || file.st_mode & 0o100 == 0 {
            return "The script is not a regular file that you can run, so it cannot run."
        }
        let parent = (path as NSString).deletingLastPathComponent
        var folder = stat()
        let folderExposed = stat(parent, &folder) == 0 && folder.st_mode & 0o022 != 0 && folder.st_mode & 0o1000 == 0
        let owner = file.st_uid == uid || file.st_uid == 0
        if !owner || file.st_mode & 0o022 != 0 || folderExposed {
            return "The script can be changed by other users or apps on this Mac. Since it runs automatically, restrict who can change it. Scripts that others can change will not run."
        }
        return nil
    }
}
