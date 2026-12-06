import Foundation
import CoreFoundation
import Darwin

public struct WatchedTarget: Equatable, Identifiable {
    public var uuid: String
    public var displayName: String
    public var confirmed: Bool
    public var enabled: Bool
    public var handle: String?
    public var id: String { handle ?? uuid.lowercased() }
    public init(uuid: String, displayName: String, confirmed: Bool, enabled: Bool = true, handle: String? = nil) {
        self.uuid = uuid
        self.displayName = displayName
        self.confirmed = confirmed
        self.enabled = enabled
        self.handle = handle
    }
}

/// One thing that runs when someone you watch is active: an Apple Shortcut or a script on this Mac.
/// Actions are set up here, on this Mac. Nothing from Snapchat is ever placed in a command line.
public struct TriggerAction: Equatable, Identifiable {
    public enum Kind: String, Equatable { case shortcut, script }
    public static let maximum = 10
    public var id: String
    public var label: String
    public var enabled: Bool
    public var kind: Kind
    public var shortcut: String
    public var script: String
    /// Nil follows the main list of activity types.
    public var eventTypes: [String]?
    /// The saved person's conversation signal; empty means everyone you watch.
    public var person: String
    public var inputFields: [String]
    public var timeoutSeconds: Int?

    public init(id: String, label: String = "", enabled: Bool = true, kind: Kind, shortcut: String = "", script: String = "",
                eventTypes: [String]? = nil, person: String = "", inputFields: [String] = [], timeoutSeconds: Int? = nil) {
        self.id = id; self.label = label; self.enabled = enabled; self.kind = kind; self.shortcut = shortcut
        self.script = script; self.eventTypes = eventTypes; self.person = person; self.inputFields = inputFields
        self.timeoutSeconds = timeoutSeconds
    }

    /// What to call the action when the person left the name empty.
    public var title: String {
        let name = label.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { return name }
        let detail = kind == .shortcut ? shortcut : (script as NSString).lastPathComponent
        return detail.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func newID(avoiding existing: [TriggerAction]) -> String {
        var number = 1
        while existing.contains(where: { $0.id == "a\(number)" }) { number += 1 }
        return "a\(number)"
    }

    fileprivate var storedLabel: String {
        var result = ""
        for character in title {
            guard (result + String(character)).utf16.count <= 64 else { break }
            result.append(character)
        }
        return result
    }
}

public struct SettingsDraft: Equatable {
    public var triggerEnabled: Bool
    public var triggerDryRun: Bool
    public var eventTypes: [String]
    public var actions: [TriggerAction] = [] {
        // Nothing left to run, so automatic actions cannot stay on.
        didSet { if !actions.contains(where: \.enabled) { triggerEnabled = false } }
    }
    public var triggerCooldown: String
    public var triggerTimeout: String
    public var gap: String
    public var alertsEnabled: Bool
    public var alertsDryRun: Bool
    public var alertsCooldown: String
    public var alertsTimeout: String
    public var newTarget: String?
    public var targetHandle: String? = nil
    public var targetLabel: String? = nil
    public var targets: [WatchedTarget] = []

    /// The Shortcut chosen during first-time setup (the action named "shortcut").
    public var primaryShortcut: String { actions.first { $0.id == "shortcut" }?.shortcut ?? "" }
    public var hasScriptAction: Bool { actions.contains { $0.kind == .script } }
}

public struct SettingChange {
    public let field: String
    public let oldValue: String
    public let newValue: String
}

public enum ShortcutAction {
    public static func select(_ name: String, in draft: inout SettingsDraft) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var actions = draft.actions.filter { $0.id != "shortcut" && $0.id != "script" }
        if !trimmed.isEmpty { actions.insert(TriggerAction(id: "shortcut", kind: .shortcut, shortcut: name), at: 0) }
        draft.actions = actions
        draft.triggerEnabled = !trimmed.isEmpty
        draft.triggerDryRun = false
    }
}

public enum GuidedSetupShortcut {
    public static func draft(document: ConfigDocument, name: String, freshSetup: Bool) throws -> SettingsDraft {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw SettingsError.invalid("Enter a Shortcut name.") }
        var draft = document.initial
        if freshSetup {
            guard !draft.hasScriptAction else {
                throw SettingsError.invalid("An existing script needs review in Settings.")
            }
        }
        ShortcutAction.select(name, in: &draft)
        try document.validate(draft)
        return draft
    }
}

public enum SettingsError: LocalizedError {
    case invalid(String), conflict, validation, applyFailed(String), rollbackFailed(String)
    public var errorDescription: String? {
        switch self {
        case .invalid(let message), .applyFailed(let message), .rollbackFailed(let message): return message
        case .conflict: return "Configuration changed externally. Reload it and review your changes again."
        case .validation: return "Backend validation failed or could not run. No configuration was applied."
        }
    }
}

private func dictionary(_ value: Any?) throws -> [String: Any] {
    guard let value else { return [:] }
    guard let value = value as? [String: Any] else { throw SettingsError.invalid("Configuration section is invalid.") }
    return value
}
private func boolValue(_ value: Any?, _ fallback: Bool) throws -> Bool {
    guard let value else { return fallback }
    guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
        throw SettingsError.invalid("A configuration boolean is invalid.")
    }
    return number.boolValue
}
private func integerString(_ value: Any?, _ fallback: Int) throws -> String {
    guard let value else { return String(fallback) }
    guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
          number.doubleValue.rounded() == number.doubleValue else { throw SettingsError.invalid("A configuration number is invalid.") }
    return number.stringValue
}
private func textValue(_ value: Any?, _ fallback: String = "") throws -> String {
    guard let value else { return fallback }
    guard let text = value as? String else { throw SettingsError.invalid("A configuration text field is invalid.") }
    return text
}
private let eventOptions = ["chat", "snap", "calling", "missed_call", "typing", "unrecognized"]
private let shortcutInputOptions = ["sender", "activity", "time"]

public struct ConfigDocument {
    public let original: Data
    public let initial: SettingsDraft
    private let root: [String: Any]

    public init(data: Data) throws {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SettingsError.invalid("Configuration must be a JSON object.")
        }
        let trigger = try dictionary(json["trigger"])
        let monitor = try dictionary(json["monitor"])
        let alerts = try dictionary(monitor["alerts"])
        let types: [String]
        if let input = trigger["eventTypes"] {
            guard let array = input as? [String] else { throw SettingsError.invalid("Trigger event types are invalid.") }
            types = array
        } else { types = ["chat", "snap", "calling", "missed_call"] }
        let inputFields: [String]
        if let input = trigger["shortcutInputFields"] {
            guard let array = input as? [String] else { throw SettingsError.invalid("Shortcut input fields are invalid.") }
            inputFields = array
        } else { inputFields = [] }
        let actions: [TriggerAction]
        if let stored = trigger["actions"] {
            actions = try Self.parseActions(stored)
        } else {
            // Older settings had one Shortcut and one script; they become two actions for everyone.
            var migrated: [TriggerAction] = []
            let shortcut = try textValue(trigger["shortcut"])
            let script = try textValue(trigger["script"])
            if !shortcut.isEmpty { migrated.append(TriggerAction(id: "shortcut", kind: .shortcut, shortcut: shortcut, inputFields: inputFields)) }
            if !script.isEmpty { migrated.append(TriggerAction(id: "script", kind: .script, script: script)) }
            actions = migrated
        }
        self.root = json
        self.original = data
        var initial = SettingsDraft(
            triggerEnabled: try boolValue(trigger["enabled"], false),
            triggerDryRun: try boolValue(trigger["dryRun"], true),
            eventTypes: types, actions: actions,
            triggerCooldown: try integerString(trigger["cooldownSeconds"], 30),
            triggerTimeout: try integerString(trigger["timeoutSeconds"], 30),
            gap: try integerString(monitor["gapSeconds"], 120),
            alertsEnabled: try boolValue(alerts["enabled"], false), alertsDryRun: try boolValue(alerts["dryRun"], true),
            alertsCooldown: try integerString(alerts["cooldownSeconds"], 300),
            alertsTimeout: try integerString(alerts["timeoutSeconds"], 10), newTarget: nil)
        if let values = json["targets"] {
            guard let entries = values as? [[String: Any]] else { throw SettingsError.invalid("Watched people are invalid.") }
            initial.targets = try entries.map { entry in
                guard Set(entry.keys).isSubset(of: ["uuid", "displayName", "confirmed", "enabled"]) else {
                    throw SettingsError.invalid("Watched people contain unsupported fields.")
                }
                return WatchedTarget(uuid: try textValue(entry["uuid"]).lowercased(),
                    displayName: try textValue(entry["displayName"]),
                    confirmed: try boolValue(entry["confirmed"], false), enabled: try boolValue(entry["enabled"], true))
            }
        } else {
            let uuid = try textValue(json["targetUuid"]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let name = try textValue(json["targetName"]).trimmingCharacters(in: .whitespacesAndNewlines)
            let confirmation = try textValue(json["confirmedTargetUuid"]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !uuid.isEmpty || !name.isEmpty {
                initial.targets = [WatchedTarget(uuid: uuid, displayName: name, confirmed: !uuid.isEmpty && uuid == confirmation)]
            }
        }
        self.initial = initial
    }

    private static func parseActions(_ value: Any) throws -> [TriggerAction] {
        let bad = SettingsError.invalid("The saved actions are invalid. Update the backend before saving.")
        guard let entries = value as? [[String: Any]] else { throw bad }
        let keys: Set<String> = ["id", "label", "enabled", "kind", "shortcut", "script", "eventTypes", "person", "inputFields", "timeoutSeconds"]
        return try entries.map { entry in
            guard Set(entry.keys).isSubset(of: keys), let id = entry["id"] as? String,
                  let kindText = entry["kind"] as? String, let kind = TriggerAction.Kind(rawValue: kindText) else { throw bad }
            var types: [String]? = nil
            if let raw = entry["eventTypes"] {
                guard let array = raw as? [String] else { throw bad }
                types = array
            }
            var fields: [String] = []
            if let raw = entry["inputFields"] {
                guard let array = raw as? [String] else { throw bad }
                fields = array
            }
            var timeout: Int? = nil
            if let raw = entry["timeoutSeconds"] {
                guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { throw bad }
                timeout = number.intValue
            }
            return TriggerAction(id: id, label: try textValue(entry["label"]), enabled: try boolValue(entry["enabled"], true),
                                 kind: kind, shortcut: try textValue(entry["shortcut"]), script: try textValue(entry["script"]),
                                 eventTypes: types, person: try textValue(entry["person"]).lowercased(),
                                 inputFields: fields, timeoutSeconds: timeout)
        }
    }

    public func validate(_ draft: SettingsDraft) throws {
        func number(_ string: String, _ range: ClosedRange<Int>, _ label: String) throws {
            guard let value = Int(string), String(value) == string, range.contains(value) else {
                throw SettingsError.invalid("\(label) must be a whole number from \(range.lowerBound) to \(range.upperBound).")
            }
        }
        try number(draft.triggerCooldown, 0...86400, "Trigger cooldown")
        try number(draft.triggerTimeout, 1...3600, "Trigger timeout")
        try number(draft.gap, 1...86400, "Gap threshold")
        try number(draft.alertsCooldown, 0...86400, "Alert cooldown")
        try number(draft.alertsTimeout, 1...3600, "Alert timeout")
        guard Set(draft.eventTypes).count == draft.eventTypes.count,
              draft.eventTypes.allSatisfy({ eventOptions.contains($0) }) else {
            throw SettingsError.invalid("Trigger event types are invalid.")
        }
        try validateActions(draft)
        if draft.actions == initial.actions, let stored = (root["trigger"] as? [String: Any])?["shortcutInputFields"] as? [String] {
            // Older input details are kept as they are, but must still be valid.
            guard Set(stored).count == stored.count, stored.allSatisfy({ shortcutInputOptions.contains($0) }) else {
                throw SettingsError.invalid("Shortcut input fields are invalid.")
            }
        }
        if let target = draft.newTarget {
            guard target.range(of: #"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"#,
                               options: .regularExpression) != nil else { throw SettingsError.invalid("Target must be a UUID.") }
        }
        if let handle = draft.targetHandle {
            guard handle.range(of: "^[0-9a-f]{20}$", options: .regularExpression) != nil,
                  let label = draft.targetLabel, !label.isEmpty, label.utf16.count <= 128,
                  label.range(of: #"(?i)[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"#, options: .regularExpression) == nil else {
                throw SettingsError.invalid("The selected contact is invalid. Reload the contact list.")
            }
        }
        func allowed(_ object: [String: Any], _ keys: [String]) throws {
            guard Set(object.keys).isSubset(of: Set(keys)) else {
                throw SettingsError.invalid("Configuration contains an unsupported field. It was preserved; update the backend before saving.")
            }
        }
        try allowed(root, ["targetUuid", "targetName", "confirmedTargetUuid", "targets", "history", "trigger", "monitor"])
        let hasTargets = root["targets"] != nil
        guard !hasTargets || !["targetUuid", "targetName", "confirmedTargetUuid"].contains(where: { root[$0] != nil }) else {
            throw SettingsError.invalid("Configuration mixes old and new watched people.")
        }
        let changingTargets = hasTargets || draft.targets != initial.targets
        if changingTargets {
            guard draft.targets.count <= 10, draft.newTarget == nil, draft.targetHandle == nil else {
                throw SettingsError.invalid("Choose up to 10 people.")
            }
            var uuids = Set<String>()
            var handles = Set<String>()
            for person in draft.targets {
                let id = person.uuid.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let label = person.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard label.utf16.count <= 256, !label.contains(where: { $0 == "\0" || $0 == "\n" || $0 == "\r" }) else {
                    throw SettingsError.invalid("A watched person's name is invalid.")
                }
                if let handle = person.handle {
                    guard id.isEmpty, handle.range(of: "^[0-9a-f]{20}$", options: .regularExpression) != nil,
                          !label.isEmpty, handles.insert(handle).inserted else {
                        throw SettingsError.invalid("A selected person is invalid or duplicated.")
                    }
                } else {
                    guard person.uuid.utf16.count <= 36, UUID(uuidString: id) != nil, uuids.insert(id).inserted else {
                        throw SettingsError.invalid("A watched person has an invalid or duplicate conversation signal.")
                    }
                }
            }
        }
        let history = try dictionary(root["history"])
        let trigger = try dictionary(root["trigger"])
        let monitor = try dictionary(root["monitor"])
        let alerts = try dictionary(monitor["alerts"])
        try allowed(history, ["targetOnly", "eventTypes", "retentionDays", "jsonlAll"])
        try allowed(trigger, ["enabled", "dryRun", "eventTypes", "cooldownSeconds", "timeoutSeconds", "shortcut", "script", "shortcutInputFields", "actions"])
        try allowed(monitor, ["gapSeconds", "alerts"])
        try allowed(alerts, ["enabled", "dryRun", "cooldownSeconds", "timeoutSeconds"])
        _ = try boolValue(history["targetOnly"], true)
        _ = try boolValue(history["jsonlAll"], true)
        try number(try integerString(history["retentionDays"], 30), 1...3650, "Retention")
        if let value = history["eventTypes"] {
            guard let values = value as? [String], Set(values).count == values.count,
                  values.allSatisfy({ eventOptions.contains($0) }) else { throw SettingsError.invalid("History event types are invalid.") }
        }
        let target = try textValue(root["targetUuid"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let confirmed = try textValue(root["confirmedTargetUuid"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let name = try textValue(root["targetName"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let uuidPattern = #"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"#
        func validUUID(_ value: String) -> Bool { value.range(of: uuidPattern, options: .regularExpression) != nil }
        let selected = draft.newTarget ?? target
        let selectedConfirmed = draft.newTarget ?? confirmed
        guard name.utf16.count <= 256, !name.contains(where: { $0 == "\0" || $0 == "\n" || $0 == "\r" }),
              (selected.isEmpty || validUUID(selected)), hasTargets || !selected.isEmpty || !name.isEmpty,
              selectedConfirmed.isEmpty || validUUID(selectedConfirmed) else {
            throw SettingsError.invalid("Configured target is invalid.")
        }
        if draft.triggerEnabled {
            guard draft.actions.contains(where: \.enabled) else {
                throw SettingsError.invalid("Add an action before turning on automatic actions.")
            }
            if !changingTargets {
                guard draft.targetHandle != nil || (!selected.isEmpty && selected.lowercased() == selectedConfirmed.lowercased()) else {
                    throw SettingsError.invalid("Confirm a person in People before turning on actions in this older setup.")
                }
            }
        }
    }

    private func validateActions(_ draft: SettingsDraft) throws {
        let bad = { (message: String) in SettingsError.invalid(message) }
        guard draft.actions.count <= TriggerAction.maximum else { throw bad("Use up to \(TriggerAction.maximum) actions.") }
        let known = Set(draft.targets.map { $0.uuid.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty } + [(root["targetUuid"] as? String ?? "").lowercased(), (draft.newTarget ?? "").lowercased()].filter { !$0.isEmpty })
        var ids = Set<String>()
        for action in draft.actions {
            guard action.id.range(of: "^[a-z0-9][a-z0-9-]{0,31}$", options: .regularExpression) != nil, ids.insert(action.id).inserted else {
                throw bad("An action has an invalid or repeated name.")
            }
            for text in [action.label, action.shortcut, action.script] {
                guard !text.contains(where: { $0 == "\0" || $0 == "\n" || $0 == "\r" }) else {
                    throw bad("An action contains invalid text.")
                }
            }
            guard !action.storedLabel.isEmpty, action.label.utf16.count <= 64 else { throw bad("Give each action a short name (up to 64 characters).") }
            let shortcut = action.shortcut.trimmingCharacters(in: .whitespacesAndNewlines)
            let script = action.script.trimmingCharacters(in: .whitespacesAndNewlines)
            switch action.kind {
            case .shortcut:
                guard !shortcut.isEmpty, script.isEmpty, action.shortcut.utf16.count <= 256 else { throw bad("Choose a Shortcut for each Shortcut action.") }
            case .script:
                guard !script.isEmpty, shortcut.isEmpty, action.script.utf16.count <= 4096 else { throw bad("Choose a script file for each script action.") }
                guard script.hasPrefix("/") else { throw bad("Script path must be absolute.") }
            }
            if let types = action.eventTypes {
                guard !types.isEmpty, Set(types).count == types.count, types.allSatisfy({ eventOptions.contains($0) }) else {
                    throw bad("An action has invalid activity types.")
                }
            }
            if !action.person.isEmpty {
                guard action.person.range(of: #"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"#, options: .regularExpression) != nil,
                      known.contains(action.person) else {
                    throw bad("An action is set for a person who is no longer in your list. Change the action or add the person back.")
                }
            }
            let allowedFields = action.kind == .script ? ["sender"] : shortcutInputOptions
            guard Set(action.inputFields).count == action.inputFields.count, action.inputFields.allSatisfy(allowedFields.contains) else {
                throw bad("Action input details are invalid.")
            }
            if let timeout = action.timeoutSeconds {
                guard (1...3600).contains(timeout) else { throw bad("An action time limit must be from 1 to 3600 seconds.") }
            }
        }
    }

    public func reviewChanges(_ draft: SettingsDraft) throws -> [SettingChange] {
        try validate(draft)
        return changes(draft)
    }

    public func changes(_ draft: SettingsDraft) -> [SettingChange] {
        var result: [SettingChange] = []
        func add<T: Equatable>(_ name: String, _ old: T, _ new: T, _ display: (T) -> String) {
            if old != new { result.append(SettingChange(field: name, oldValue: display(old), newValue: display(new))) }
        }
        let flag: (Bool) -> String = { $0 ? "On" : "Off" }
        let text: (String) -> String = { $0.isEmpty ? "(empty)" : $0 }
        add("Trigger enabled", initial.triggerEnabled, draft.triggerEnabled, flag)
        add("Trigger dry run", initial.triggerDryRun, draft.triggerDryRun, flag)
        add("Trigger event types", initial.eventTypes, draft.eventTypes, { $0.joined(separator: ", ") })
        add("Actions", initial.actions, draft.actions, { Self.summary($0) })
        add("Trigger cooldown", initial.triggerCooldown, draft.triggerCooldown, text)
        add("Trigger timeout", initial.triggerTimeout, draft.triggerTimeout, text)
        add("Gap threshold", initial.gap, draft.gap, text)
        add("Alerts enabled", initial.alertsEnabled, draft.alertsEnabled, flag)
        add("Alerts dry run", initial.alertsDryRun, draft.alertsDryRun, flag)
        add("Alerts cooldown", initial.alertsCooldown, draft.alertsCooldown, text)
        add("Alerts timeout", initial.alertsTimeout, draft.alertsTimeout, text)
        if draft.newTarget != nil || draft.targetHandle != nil {
            result.append(SettingChange(field: "Target", oldValue: "Current target", newValue: draft.targetLabel ?? "Changed (hidden)"))
        }
        if draft.targets != initial.targets {
            func summary(_ targets: [WatchedTarget]) -> String {
                targets.isEmpty ? "None" : targets.map { target in
                    let name = target.displayName
                    let hasUUID = name.range(of: #"(?i)[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"#, options: .regularExpression) != nil
                    let label = name.isEmpty || hasUUID ? "Unnamed person" : name
                    return "\(label) (\(target.enabled ? "on" : "off"))"
                }.joined(separator: ", ")
            }
            result.append(SettingChange(field: "Watched people", oldValue: summary(initial.targets), newValue: summary(draft.targets)))
        }
        return result
    }

    /// Names and kinds only: script paths and Shortcut names stay out of review text and exports.
    static func summary(_ actions: [TriggerAction]) -> String {
        if actions.isEmpty { return "None" }
        let labels = ["sender": "sender", "activity": "activity", "time": "time"]
        return actions.map { action in
            var parts = [action.kind == .shortcut ? "Shortcut" : "Script", action.enabled ? "on" : "off"]
            parts.append(action.person.isEmpty ? "everyone" : "one person")
            if let types = action.eventTypes { parts.append(types.joined(separator: "/")) }
            if !action.inputFields.isEmpty { parts.append("sends " + action.inputFields.map { labels[$0] ?? $0 }.joined(separator: "+")) }
            if let timeout = action.timeoutSeconds { parts.append("\(timeout)s limit") }
            return "\(action.title.isEmpty ? "(unnamed)" : action.title) (\(parts.joined(separator: ", ")))"
        }.joined(separator: "; ")
    }

    public func encoded(_ draft: SettingsDraft) throws -> Data {
        try validate(draft)
        var updated = root
        var trigger = try dictionary(root["trigger"])
        var monitor = try dictionary(root["monitor"])
        var alerts = try dictionary(monitor["alerts"])
        func set<T: Equatable>(_ key: String, _ old: T, _ new: T, in dict: inout [String: Any], value: Any) {
            if old != new { dict[key] = value }
        }
        set("enabled", initial.triggerEnabled, draft.triggerEnabled, in: &trigger, value: draft.triggerEnabled)
        set("dryRun", initial.triggerDryRun, draft.triggerDryRun, in: &trigger, value: draft.triggerDryRun)
        set("eventTypes", initial.eventTypes, draft.eventTypes, in: &trigger, value: draft.eventTypes)
        if initial.actions != draft.actions {
            // Actions replace the older single Shortcut and script fields completely.
            trigger.removeValue(forKey: "shortcut")
            trigger.removeValue(forKey: "script")
            trigger.removeValue(forKey: "shortcutInputFields")
            trigger["actions"] = draft.actions.map { action -> [String: Any] in
                var entry: [String: Any] = ["id": action.id, "label": action.storedLabel, "enabled": action.enabled, "kind": action.kind.rawValue]
                if action.kind == .shortcut { entry["shortcut"] = action.shortcut } else { entry["script"] = action.script }
                if let types = action.eventTypes { entry["eventTypes"] = types }
                if !action.person.isEmpty { entry["person"] = action.person }
                if !action.inputFields.isEmpty { entry["inputFields"] = action.inputFields }
                if let timeout = action.timeoutSeconds { entry["timeoutSeconds"] = timeout }
                return entry
            }
        }
        set("cooldownSeconds", initial.triggerCooldown, draft.triggerCooldown, in: &trigger, value: Int(draft.triggerCooldown)!)
        set("timeoutSeconds", initial.triggerTimeout, draft.triggerTimeout, in: &trigger, value: Int(draft.triggerTimeout)!)
        set("gapSeconds", initial.gap, draft.gap, in: &monitor, value: Int(draft.gap)!)
        set("enabled", initial.alertsEnabled, draft.alertsEnabled, in: &alerts, value: draft.alertsEnabled)
        set("dryRun", initial.alertsDryRun, draft.alertsDryRun, in: &alerts, value: draft.alertsDryRun)
        set("cooldownSeconds", initial.alertsCooldown, draft.alertsCooldown, in: &alerts, value: Int(draft.alertsCooldown)!)
        set("timeoutSeconds", initial.alertsTimeout, draft.alertsTimeout, in: &alerts, value: Int(draft.alertsTimeout)!)
        if initial.triggerEnabled != draft.triggerEnabled || initial.triggerDryRun != draft.triggerDryRun ||
            initial.eventTypes != draft.eventTypes || initial.actions != draft.actions ||
            initial.triggerCooldown != draft.triggerCooldown || initial.triggerTimeout != draft.triggerTimeout { updated["trigger"] = trigger }
        if initial.alertsEnabled != draft.alertsEnabled || initial.alertsDryRun != draft.alertsDryRun ||
            initial.alertsCooldown != draft.alertsCooldown || initial.alertsTimeout != draft.alertsTimeout { monitor["alerts"] = alerts }
        if initial.gap != draft.gap || monitor["alerts"] != nil && (
            initial.alertsEnabled != draft.alertsEnabled || initial.alertsDryRun != draft.alertsDryRun ||
            initial.alertsCooldown != draft.alertsCooldown || initial.alertsTimeout != draft.alertsTimeout) { updated["monitor"] = monitor }
        if let target = draft.newTarget { updated["targetUuid"] = target.lowercased(); updated["confirmedTargetUuid"] = target.lowercased() }
        if draft.targets != initial.targets {
            guard draft.targets.allSatisfy({ $0.handle == nil }) else {
                throw SettingsError.invalid("Selected people must be resolved before saving.")
            }
            updated.removeValue(forKey: "targetUuid")
            updated.removeValue(forKey: "targetName")
            updated.removeValue(forKey: "confirmedTargetUuid")
            updated["targets"] = draft.targets.map {
                ["uuid": $0.uuid.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                 "displayName": $0.displayName.trimmingCharacters(in: .whitespacesAndNewlines),
                 "confirmed": $0.confirmed, "enabled": $0.enabled] as [String: Any]
            }
        }
        return try JSONSerialization.data(withJSONObject: updated, options: [.prettyPrinted, .sortedKeys]) + Data("\n".utf8)
    }
}

public struct SettingsStore {
    public let config: URL
    public let backup: URL
    public init(checkout: URL) {
        config = checkout.appendingPathComponent("helper/config.json")
        backup = checkout.appendingPathComponent("helper/data/config.json.bak")
    }
    public func load() throws -> ConfigDocument { try ConfigDocument(data: Data(contentsOf: config)) }

    public func applySelection(document: ConfigDocument, draft: SettingsDraft,
                               resolve: (String, String) throws -> String, pin: (String) throws -> Void,
                               validateBackend: (URL) throws -> Bool, restart: () throws -> Void) throws {
        var resolved = draft
        let handle = draft.targetHandle
        let peopleHandles = draft.targets.compactMap(\.handle)
        for index in resolved.targets.indices {
            if let handle = resolved.targets[index].handle {
                resolved.targets[index].uuid = try resolve(handle, resolved.targets[index].displayName)
                resolved.targets[index].handle = nil
            }
        }
        if let handle {
            guard let label = draft.targetLabel else { throw SettingsError.invalid("The selected contact is invalid.") }
            resolved.newTarget = try resolve(handle, label)
            resolved.targetHandle = nil
        }
        try apply(document: document, draft: resolved, validateBackend: validateBackend, restart: restart)
        if let handle {
            do { try pin(handle) }
            catch { throw SettingsError.applyFailed("Settings were applied, but retaining the selected contact failed. Reload contacts and rename it to keep it.") }
        }
        for handle in peopleHandles {
            do { try pin(handle) }
            catch { throw SettingsError.applyFailed("Settings were applied, but retaining a selected contact failed. Reload contacts and rename it to keep it.") }
        }
    }

    private func writeTemporary(_ data: Data, directory: URL, mode: mode_t) throws -> URL {
        let url = directory.appendingPathComponent(".config-\(UUID().uuidString).tmp")
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode)
        guard fd >= 0 else { throw SettingsError.invalid("Cannot create a private temporary configuration file.") }
        do {
            guard fchmod(fd, mode) == 0 else { throw SettingsError.invalid("Cannot preserve configuration permissions.") }
            try data.withUnsafeBytes { bytes in
                var offset = 0
                while offset < bytes.count {
                    let written = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                    guard written > 0 else { throw SettingsError.invalid("Cannot write temporary configuration.") }
                    offset += written
                }
            }
            guard fsync(fd) == 0 else { throw SettingsError.invalid("Cannot flush temporary configuration.") }
            close(fd)
            return url
        } catch { close(fd); unlink(url.path); throw error }
    }

    private func replace(_ source: URL, _ destination: URL) throws {
        guard rename(source.path, destination.path) == 0 else {
            throw SettingsError.invalid("Cannot atomically replace configuration.")
        }
    }

    public func apply(document: ConfigDocument, draft: SettingsDraft,
                      validateBackend: (URL) throws -> Bool, restart: () throws -> Void) throws {
        guard !document.changes(draft).isEmpty else { return }
        let candidate = try document.encoded(draft)
        let attrs = try FileManager.default.attributesOfItem(atPath: config.path)
        guard attrs[.type] as? FileAttributeType == .typeRegular,
              let permissions = attrs[.posixPermissions] as? NSNumber else {
            throw SettingsError.invalid("Configuration must be a regular file.")
        }
        // Saving never leaves the file readable by group or others; it holds people and IDs.
        let privateMode = mode_t(permissions.intValue & 0o600)
        guard try Data(contentsOf: config) == document.original else { throw SettingsError.conflict }
        let temporary = try writeTemporary(candidate, directory: config.deletingLastPathComponent(), mode: privateMode)
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard try validateBackend(temporary) else { throw SettingsError.validation }
        guard try Data(contentsOf: temporary) == candidate else { throw SettingsError.validation }
        guard try Data(contentsOf: config) == document.original else { throw SettingsError.conflict }
        let saved = try writeTemporary(document.original, directory: backup.deletingLastPathComponent(), mode: 0o600)
        defer { try? FileManager.default.removeItem(at: saved) }
        try replace(saved, backup)
        guard try Data(contentsOf: config) == document.original else { throw SettingsError.conflict }
        try replace(temporary, config)
        do { try restart() }
        catch {
            do {
                guard try Data(contentsOf: config) == candidate else {
                    throw SettingsError.rollbackFailed("Watcher failed to restart; configuration changed externally, so automatic rollback was refused. The backup remains available.")
                }
                let rollback = try writeTemporary(document.original, directory: config.deletingLastPathComponent(), mode: privateMode)
                defer { try? FileManager.default.removeItem(at: rollback) }
                try replace(rollback, config)
                try restart()
            } catch let failure as SettingsError { throw SettingsError.rollbackFailed("Watcher restart failed. \(failure.localizedDescription)") }
            catch { throw SettingsError.rollbackFailed("Previous configuration was restored, but the watcher did not restart. Check the agents manually.") }
            throw SettingsError.applyFailed("Watcher restart failed. Previous configuration was restored and the watcher was restarted.")
        }
    }
}
