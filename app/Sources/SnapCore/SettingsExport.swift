import Foundation

public enum SettingsExport {
    public static func redacted(_ draft: SettingsDraft) throws -> Data {
        let eventTypes = Set(["chat", "snap", "calling", "missed_call", "typing", "unrecognized"])
        let inputFields = Set(["sender", "activity", "time"])
        var values: [String: Any] = [
            "version": 1,
            "automaticActionsEnabled": draft.triggerEnabled,
            "testMode": draft.triggerDryRun,
            "activityTypes": draft.eventTypes.filter { eventTypes.contains($0) },
            "shortcutInputFields": draft.shortcutInputFields.filter { inputFields.contains($0) },
            "alertsEnabled": draft.alertsEnabled,
            "alertsTestMode": draft.alertsDryRun
        ]
        for (key, value) in [
            ("actionCooldownSeconds", draft.triggerCooldown), ("actionTimeoutSeconds", draft.triggerTimeout),
            ("alertThresholdSeconds", draft.gap), ("alertCooldownSeconds", draft.alertsCooldown),
            ("alertTimeoutSeconds", draft.alertsTimeout)
        ] {
            if let number = Int(value), number >= 0 { values[key] = number }
        }
        return try JSONSerialization.data(withJSONObject: values, options: [.prettyPrinted, .sortedKeys])
    }
}
