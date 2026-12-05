import Foundation

public struct ShortcutChoice: Equatable, Identifiable {
    public let name: String
    public let duplicate: Bool
    public var id: String { name }
}

public enum ShortcutCatalogError: Error {
    case unavailable
}

public struct ShortcutCatalog {
    public let runner: ValidationRunning
    public init(runner: ValidationRunning = ValidationProcessRunner()) {
        self.runner = runner
    }

    public func list() throws -> [ShortcutChoice] {
        let result = try runner.run(node: "/usr/bin/shortcuts", arguments: ["list"])
        guard result.status == 0, !result.truncated, result.stderr.isEmpty else {
            throw ShortcutCatalogError.unavailable
        }
        let lines = result.stdout.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        guard lines.allSatisfy({ !$0.isEmpty && $0.utf16.count <= 256 &&
            !$0.contains(where: { $0 == "\0" || $0 == "\r" }) }) else {
            throw ShortcutCatalogError.unavailable
        }
        var counts: [String: Int] = [:]
        for line in lines { counts[line.trimmingCharacters(in: .whitespacesAndNewlines), default: 0] += 1 }
        return Set(lines).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .map {
                let normalized = $0.trimmingCharacters(in: .whitespacesAndNewlines)
                return ShortcutChoice(name: $0, duplicate: normalized != $0 || counts[normalized, default: 0] > 1)
            }
    }
}
