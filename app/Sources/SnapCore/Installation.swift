import Foundation
import Darwin

public enum InstallationRecovery: Equatable {
    case migration, runtimeUpdate, profileSwitch, freshSetup, uninstall, needsReview
}

public enum InstallationAssessment: Equatable {
    case existing(URL)
    case incomplete(URL?)
    case uncertain
    case recovery(InstallationRecovery)
    case fresh
}

public enum GuidedSetupRouting {
    public enum Stage: Equatable { case welcome, signIn, person, shortcut, finished }

    public static func stage(signingIn: Bool, connectionChecked: Bool, personComplete: Bool,
                             finished: Bool) -> Stage {
        if finished { return .finished }
        if !signingIn { return .welcome }
        if !connectionChecked { return .signIn }
        return personComplete ? .shortcut : .person
    }

    public static func isActive(assessment: InstallationAssessment, freshAwaitingSignIn: Bool,
                                profileAwaitingSignIn: Bool) -> Bool {
        switch assessment {
        case .fresh, .recovery(.freshSetup):
            return true
        case .existing:
            return freshAwaitingSignIn || profileAwaitingSignIn
        case .recovery, .incomplete, .uncertain:
            return false
        }
    }
}

public struct SetupPresentation {
    public let title: String
    public let message: String
    public let steps: [String]

    public init(assessment: InstallationAssessment) {
        switch assessment {
        case .fresh:
            title = "Welcome to Snapchat Notify"
            message = "No existing setup was found in the checked locations. Review the setup before anything is installed or started."
            steps = [
                "Install Google Chrome and sign in to Snapchat Web yourself after setup.",
                "Choose the people and Shortcut you want to use.",
                "Monitoring needs a logged-in Mac and cannot run while it sleeps. A healthy status cannot guarantee every activity is detected."
            ]
        case .incomplete:
            title = "An existing setup needs attention"
            message = "A setup was found, but its configuration or required files could not be verified. Your files have not been changed."
            steps = ["Check the existing setup and complete any missing steps before continuing. Do not create a replacement setup."]
        case .recovery:
            title = "Recovery needs attention"
            message = "A previous move or update needs review before setup or monitoring controls can be used. Existing files are preserved."
            steps = []
        case .uncertain:
            title = "Existing setup may need attention"
            message = "The app cannot safely determine which setup to use. Existing files have not been changed."
            steps = ["Check for an existing setup or conflicting installations before continuing. Do not create a replacement setup."]
        case .existing:
            title = "Existing setup"
            message = "Your existing setup is selected."
            steps = []
        }
    }
}

public struct InstallationInspector {
    public let home: URL
    public let savedPath: String?
    public let managedAdoptionApplied: Bool

    public init(home: URL, savedPath: String?, managedAdoptionApplied: Bool) {
        self.home = home.standardizedFileURL
        self.savedPath = savedPath
        self.managedAdoptionApplied = managedAdoptionApplied
    }

    private enum Item {
        case missing, directory, regular, other, inaccessible
    }

    private func item(_ url: URL) -> Item {
        var metadata = stat()
        guard lstat(url.path, &metadata) == 0 else {
            return errno == ENOENT ? .missing : .inaccessible
        }
        switch metadata.st_mode & S_IFMT {
        case S_IFDIR: return .directory
        case S_IFREG: return .regular
        default: return .other
        }
    }

    public func inspect() -> InstallationAssessment {
        guard item(home) == .directory else { return .uncertain }
        switch item(home.appendingPathComponent("Library/Application Support/SnapchatNotify-uninstall.json")) {
        case .missing: break
        case .regular: return .recovery(.uninstall)
        default: return .recovery(.needsReview)
        }
        let managed = home.appendingPathComponent("Library/Application Support/SnapchatNotify").standardizedFileURL
        let migrationFile = managed.appendingPathComponent("migration.json")
        let updateFile = managed.appendingPathComponent("runtime-update.json")
        let profileFile = managed.appendingPathComponent("profile-switch.json")
        let setupFile = managed.appendingPathComponent("fresh-setup.json")
        let migrationItem = item(migrationFile)
        let updateItem = item(updateFile)
        let profileItem = item(profileFile)
        let setupItem = item(setupFile)
        guard migrationItem == .missing || migrationItem == .regular,
              updateItem == .missing || updateItem == .regular,
              profileItem == .missing || profileItem == .regular,
              setupItem == .missing || setupItem == .regular else { return .recovery(.needsReview) }

        let checks = LiveMigrationChecks(home: home)
        let migration: MigrationJournal?
        let update: RuntimeUpdateJournal?
        let profile: ProfileSwitchJournal?
        let setup: FreshSetupJournal?
        do {
            migration = try checks.service().journal()
            update = try checks.runtimeUpdateService().journal()
            profile = try checks.profileSwitchService().journal()
            setup = try checks.freshSetupService().journal()
        } catch { return .recovery(.needsReview) }
        let migrationPending = migration?.state == "pending"
        let updatePending = update?.state == "pending"
        let profilePending = profile?.state == "pending"
        let setupPending = setup?.state == "pending"
        if [migrationPending, updatePending, profilePending, setupPending].filter({ $0 }).count > 1 { return .recovery(.needsReview) }
        if migrationPending { return .recovery(.migration) }
        if updatePending { return .recovery(.runtimeUpdate) }
        if profilePending { return .recovery(.profileSwitch) }
        if setupPending { return .recovery(.freshSetup) }

        var candidates = [
            managed,
            home.appendingPathComponent("GitHub/snapchat-notify"),
            home.appendingPathComponent("GitHub/snapchat-notify-app"),
            home.appendingPathComponent("Documents/GitHub/snapchat-notify"),
            home.appendingPathComponent("snapchat-notify")
        ].map(\.standardizedFileURL)
        var saved: URL?
        if let savedPath {
            guard savedPath.hasPrefix("/"), !savedPath.isEmpty else { return .uncertain }
            saved = URL(fileURLWithPath: savedPath, isDirectory: true).standardizedFileURL
            guard let saved, item(saved) == .directory else { return .uncertain }
            candidates.append(saved)
        }
        var seen = Set<String>()
        candidates = candidates.filter { seen.insert($0.path).inserted }

        var found: [(URL, Bool)] = []
        for candidate in candidates {
            switch item(candidate) {
            case .missing: continue
            case .directory: break
            case .regular, .other, .inaccessible: return .uncertain
            }
            let config = candidate.appendingPathComponent("helper/config.json")
            let cli = candidate.path == managed.path
                ? candidate.appendingPathComponent("runtime/helper/cli.js")
                : candidate.appendingPathComponent("helper/cli.js")
            let configItem = item(config)
            let cliItem = item(cli)
            if configItem == .inaccessible || cliItem == .inaccessible { return .uncertain }
            var valid = false
            if configItem == .regular, cliItem == .regular {
                do {
                    let attributes = try FileManager.default.attributesOfItem(atPath: config.path)
                    guard let size = attributes[.size] as? NSNumber, size.intValue <= 1_048_576 else {
                        found.append((candidate, false)); continue
                    }
                    let document = try SettingsStore(checkout: candidate).load()
                    try document.validate(document.initial)
                    try validateForInstallation(document)
                    valid = true
                } catch {
                    valid = false
                }
            }
            found.append((candidate, valid))
        }

        // A completed or rolled-back migration intentionally retains its source and managed copy.
        if let migration, ["complete", "rolled_back"].contains(migration.state) {
            let source = URL(fileURLWithPath: migration.source, isDirectory: true).standardizedFileURL
            if migration.state == "complete", saved?.path == source.path, !managedAdoptionApplied {
                found.removeAll { $0.0.path == source.path }
            } else if migration.state == "complete", saved == nil || saved?.path == managed.path {
                found.removeAll { $0.0.path == source.path }
            } else if migration.state == "rolled_back", saved == nil || saved?.path == source.path {
                found.removeAll { $0.0.path == managed.path }
            } else if migration.state == "complete", saved?.path == source.path, managedAdoptionApplied {
                found.removeAll { $0.0.path == managed.path }
            }
        }

        guard found.count <= 1 else { return .uncertain }
        if let entry = found.first {
            return entry.1 ? .existing(entry.0) : .incomplete(entry.0)
        }

        for path in [
            home.appendingPathComponent("SnapChrome"),
            home.appendingPathComponent("Library/LaunchAgents/com.snapchat-notify.chrome.plist"),
            home.appendingPathComponent("Library/LaunchAgents/com.snapchat-notify.watcher.plist")
        ] where item(path) != .missing {
            return .uncertain
        }
        return .fresh
    }

    private func validateForInstallation(_ document: ConfigDocument) throws {
        guard let root = try JSONSerialization.jsonObject(with: document.original) as? [String: Any] else {
            throw SettingsError.validation
        }
        func checkText(_ value: Any?, maximum: Int) throws {
            guard let value else { return }
            guard let text = value as? String, text.utf16.count <= maximum,
                  !text.contains(where: { $0 == "\0" || $0 == "\n" || $0 == "\r" }) else {
                throw SettingsError.validation
            }
        }
        try checkText(root["targetUuid"], maximum: 36)
        try checkText(root["confirmedTargetUuid"], maximum: 36)
        try checkText(root["targetName"], maximum: 256)
        if let targets = root["targets"] as? [[String: Any]] {
            for target in targets {
                try checkText(target["uuid"], maximum: 36)
                try checkText(target["displayName"], maximum: 256)
            }
            let settings = document.initial
            if settings.triggerEnabled && settings.shortcut.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                settings.script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw SettingsError.validation
            }
        }
    }
}
