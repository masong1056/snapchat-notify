import Foundation

/// Combines the people in the saved configuration with the contact list so that someone
/// added by conversation signal (UUID) is shown before any contact record exists for them.
public enum WatchedPeople {
    public struct Pending: Equatable, Identifiable {
        public let index: Int
        public let label: String
        public let enabled: Bool
        public var id: Int { index }
    }

    private static let uuidPattern = #"(?i)[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"#

    /// A readable label that never exposes a conversation signal. No name is invented.
    public static func label(for target: WatchedTarget, index: Int) -> String {
        let name = target.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty || name.range(of: uuidPattern, options: .regularExpression) != nil {
            return "Unnamed person \(index + 1)"
        }
        return name
    }

    private static func normalized(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Configured people that have no selected contact record. Contacts do not expose the
    /// conversation signal, so records are paired by name first; the count of selected
    /// contacts then limits how many configured people can still be missing.
    public static func pending(targets: [WatchedTarget], contacts: [Contact]) -> [Pending] {
        let selected = contacts.filter(\.selected)
        var contactNames = selected.map { normalized($0.displayName) }
        var remaining: [Pending] = []
        for (index, target) in targets.enumerated() {
            let name = normalized(target.displayName)
            if !name.isEmpty, let match = contactNames.firstIndex(of: name) {
                contactNames.remove(at: match)
            } else {
                remaining.append(Pending(index: index, label: label(for: target, index: index), enabled: target.enabled))
            }
        }
        let missing = max(0, targets.count - selected.count)
        return remaining.count > missing ? Array(remaining.suffix(missing)) : remaining
    }

    /// Names for the overview: selected contacts first, then configured people not yet seen.
    public static func names(targets: [WatchedTarget], contacts: [Contact]) -> [String] {
        let known = contacts.filter(\.selected).map(\.displayName)
        let others = pending(targets: targets, contacts: contacts).filter(\.enabled).map(\.label)
        return known + others
    }

    public static func overviewDetail(names: [String], limit: Int = 3) -> String? {
        guard !names.isEmpty else { return nil }
        if names.count <= limit { return names.joined(separator: ", ") }
        return names.prefix(limit).joined(separator: ", ") + " and \(names.count - limit) more"
    }
}
