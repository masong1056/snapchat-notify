import Foundation

public enum OverviewTone: Equatable {
    case checking, good, caution, attention
}

public struct OverviewPresentation {
    public let tone: OverviewTone
    public let headline: String
    public let explanation: String
    public let browser: String
    public let snapchat: String
    public let target: String
    public let activity: String
    public let activityDate: Date?
    public let shortcut: String
    public let shortcutDate: Date?
    public let savedAutomation: String

    public init(status: Status?, hasRefreshed: Bool, history: HistorySnapshot?,
                historyUnavailable: Bool, settings: SettingsDraft?, requiresAttention: Bool = false) {
        if requiresAttention {
            tone = .attention
            headline = "Something needs attention"
            explanation = "Review the notices before relying on monitoring."
        } else if let status {
            switch status.overall.level {
            case .healthy:
                tone = .good
                headline = "Recent checks look good"
                explanation = "Monitoring is checking for activity. Sign-in and notification delivery cannot be confirmed."
            case .degraded:
                tone = .caution
                headline = "Monitoring may be interrupted"
                explanation = "Some activity may be missed. Check the connection and any notices below."
            case .down:
                tone = .attention
                headline = "Monitoring needs attention"
                explanation = "Monitoring is interrupted or not detected. Activity may be missed."
            case .unknown, .unverified:
                tone = .attention
                headline = "Monitoring needs attention"
                explanation = "There isn’t enough information to check monitoring. Review the notices below."
            }
        } else {
            tone = hasRefreshed ? .attention : .checking
            headline = hasRefreshed ? "Monitoring needs attention" : "Checking monitoring…"
            explanation = hasRefreshed ? "Monitoring status is unavailable." : "This usually takes a moment."
        }
        if let status {
            switch status.chrome.level {
            case .unverified: browser = "Browser is responding"
            case .down: browser = "Browser isn’t responding"
            default: browser = "Browser status is unknown"
            }
            switch status.page.level {
            case .unverified: snapchat = "Snapchat page reported connected"
            case .down: snapchat = "Snapchat page wasn’t found"
            case .degraded: snapchat = "Snapchat page needs attention"
            default: snapchat = "Snapchat connection is unknown"
            }
            if let configured = status.targetConfigured {
                if configured {
                    let count = status.targetCount
                    if let count, count > 1 {
                        target = "\(count) people selected"
                    } else {
                        target = status.overall.level == .healthy ? "Watching for selected activity" : "Person selected"
                    }
                } else {
                    target = "Choose someone to watch"
                }
            } else {
                target = "Selected person couldn’t be checked"
            }
        } else {
            browser = "Browser status is unknown"
            snapchat = "Snapchat connection is unknown"
            target = "Selected person couldn’t be checked"
        }

        if let history {
            if let event = history.lastEvent {
                activity = event.isTarget ? "\(event.type.label) linked to \(event.contactLabel ?? "a monitored person")" :
                    "\(event.type.label) from other or unconfirmed activity"
                activityDate = event.observedAt
            } else {
                activity = "No activity recorded yet"
                activityDate = nil
            }
            shortcutDate = history.lastShortcutResult?.observedAt
            switch history.lastShortcutResult?.label {
            case "Shortcut: Succeeded": shortcut = "Shortcut reported success"
            case "Shortcut: Failed": shortcut = "Shortcut failed"
            case "Shortcut: Timed out": shortcut = "Shortcut timed out"
            case "Shortcut: State error": shortcut = "Shortcut needs attention"
            case "Shortcut: Started": shortcut = "Shortcut started"
            case "Shortcut: Dry run": shortcut = "Shortcut was tested without running"
            case "Shortcut: Cooldown": shortcut = "Waiting before running another Shortcut"
            case "Shortcut: Overlap": shortcut = "Shortcut skipped while another was running"
            case "Shortcut: Duplicate": shortcut = "Duplicate Shortcut request skipped"
            case nil: shortcut = "No Shortcut result recorded yet"
            default: shortcut = "Shortcut result is unknown"
            }
        } else {
            activity = historyUnavailable ? "Activity history is unavailable" : "Checking activity…"
            activityDate = nil
            shortcut = historyUnavailable ? "Shortcut result is unavailable" : "Checking Shortcut result…"
            shortcutDate = nil
        }

        if let settings {
            if !settings.triggerEnabled {
                savedAutomation = "Last loaded settings: automatic actions are off"
            } else if settings.triggerDryRun {
                savedAutomation = "Last loaded settings: test mode is on; actions won’t run"
            } else if case let active = settings.actions.filter(\.enabled), !active.isEmpty {
                let shortcuts = active.filter { $0.kind == .shortcut }.count
                let scripts = active.count - shortcuts
                if scripts == 0 {
                    savedAutomation = shortcuts == 1 ? "Last loaded settings: Shortcut is enabled" :
                        "Last loaded settings: \(shortcuts) Shortcuts are enabled"
                } else if shortcuts == 0 {
                    savedAutomation = scripts == 1 ? "Last loaded settings: a script is enabled, not a Shortcut" :
                        "Last loaded settings: \(scripts) scripts are enabled"
                } else {
                    savedAutomation = "Last loaded settings: \(active.count) actions are enabled (\(shortcuts) Shortcut, \(scripts) script)"
                }
            } else {
                savedAutomation = "Last loaded settings: action needs attention"
            }
        } else {
            savedAutomation = "Saved action settings are unavailable"
        }
    }
}
