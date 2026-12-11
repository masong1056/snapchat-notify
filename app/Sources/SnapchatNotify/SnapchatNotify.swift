import SwiftUI
import AppKit
import SnapCore
import Darwin

enum AppBuild {
    static var number: Int? {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String).flatMap { Int($0) }
    }
    static var version: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? ""
    }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var checkout: URL?
    @Published var status: Status?
    @Published var history: HistorySnapshot?
    @Published var historyError: String?
    @Published var loadedSettings: SettingsDraft?
    @Published var configuredTargets: [WatchedTarget] = []
    var pendingSettings: (checkout: URL, document: ConfigDocument, draft: SettingsDraft)?
    @Published var settingsRevision = 0
    @Published var filter: EventType?
    @Published var newestFirst = true
    @Published var showHealth = true
    @Published var refreshedAt: Date?
    @Published var busy = false
    @Published var operationMessage: String?
    @Published var operationNeedsAttention = false
    @Published var installationMessage: String?
    @Published var settingsDiagnostic: String?
    @Published var settingsLocalError = false
    @Published var migrationBlocked = false
    @Published var migrationMessage: String?
    @Published var migrationDiagnostic: String?
    @Published var runtimeRecovery = false
    @Published var profileRecovery = false
    @Published var profileAwaitingSignIn = false
    @Published var setupRecovery = false
    @Published var setupAwaitingSignIn = false
    @Published var setupConnectionChecked = false
    @Published var setupCheckMessage: String?
    @Published var setupFinishedScreen = false
    @Published var setupFinishing = false
    @Published var uninstallComplete = false
    @Published var uninstallError: String?
    @Published var uninstallRunning = false
    @Published var usesManagedProfile = false
    @Published var runtimePreview: RuntimeUpdatePreview?
    @Published var runtimeDiagnostic: String?
    @Published var contacts: ContactsSnapshot?
    @Published var contactsError: String?
    @Published var contactsLoading = false
    @Published var discoveryStatus: DiscoveryStatus?
    @Published var browserRecovery: BrowserRecoveryNotice?
    @Published var autoRuntime: AutoRuntimeNotice?
    private var autoRuntimeConcluded = false
    private var autoRuntimeLastCheck = Date.distantPast
    private var autoRuntimeChecks = 0
    @Published var autoRuntimeStatus = "Not checked yet in this session."
    /// The blocking "Finalizing update" screen. Non-nil means nothing else in the window is reachable.
    @Published var finalizing: FinalizingState?
    private var finalizingRun: FinalizingUpdate?
    var interfaceLocked: Bool { finalizing != nil }
    @Published var discoveryUnavailable = false
    @Published var navigationRequest: AppSection?
    @Published var modeRequest: InterfaceMode?
    @Published var installationAssessment: InstallationAssessment = .uncertain
    @Published var recoveryActionAvailable = false
    let fixtureMode: Bool
    private let fixtureState: String
    private var refreshing = false
    private var contactsRefreshedAt: Date?
    private var timer: Timer?

    var guidedSetupActive: Bool {
        setupFinishedScreen || setupFinishing || GuidedSetupRouting.isActive(assessment: installationAssessment,
                                    freshAwaitingSignIn: setupAwaitingSignIn,
                                    profileAwaitingSignIn: profileAwaitingSignIn)
    }

    var managedUninstallAvailable: Bool {
        checkout == FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/SnapchatNotify").standardizedFileURL
    }

    var windowStatus: String {
        if finalizing != nil { return "Finalizing update" }
        if busy || contactsLoading { return "Working…" }
        if uninstallComplete { return "Removed" }
        if installationAssessment == .recovery(.uninstall) { return "Needs attention" }
        if guidedSetupActive { return "Setting up" }
        if overviewNeedsAttention || (status != nil && status?.overall.level != .healthy) { return "Needs attention" }
        if status?.overall.level == .healthy { return "Watching" }
        return "Checking…"
    }

    init() {
        let args = CommandLine.arguments
        let argumentPath = args.firstIndex(of: "--fixture").flatMap { index in
            args.indices.contains(index + 1) ? args[index + 1] : nil
        }
        if let fixturePath = argumentPath ?? ProcessInfo.processInfo.environment["SNAP_NOTIFY_FIXTURE_CHECKOUT"] {
            fixtureMode = true
            if let stateIndex = args.firstIndex(of: "--fixture-state"), args.indices.contains(stateIndex + 1) {
                fixtureState = args[stateIndex + 1]
            } else { fixtureState = ProcessInfo.processInfo.environment["SNAP_NOTIFY_FIXTURE_STATE"] ?? "healthy" }
            let fixture = URL(fileURLWithPath: fixturePath, isDirectory: true)
            if ProcessInfo.processInfo.environment["SNAP_NOTIFY_FIXTURE_SETUP"] == "1" {
                applyInstallation(InstallationInspector(home: fixture, savedPath: nil, managedAdoptionApplied: false).inspect())
            } else {
                checkout = fixture
                installationAssessment = .existing(fixture)
            }
        } else {
            fixtureMode = false
            fixtureState = ""
            reassessInstallation()
        }
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                await self?.refresh()
                await self?.autoUpdateRuntimeIfNeeded()
            }
        }
        if !fixtureMode, finalizingIsNeeded() {
            let run = FinalizingUpdate(version: AppBuild.version) { [weak self] state in
                Task { @MainActor in self?.finalizingChanged(state) }
            }
            finalizingRun = run
            finalizing = run.state
            // Hold every other agent-control action from the first moment, not only once the task has started.
            busy = true
            Task { @MainActor [weak self] in await self?.runFinalizing(run) }
        }
    }

    /// The first launch of a new build against an older helper, in a working setup that is not mid-setup or
    /// mid-recovery. The same gates as the background update, judged from files only so the screen can appear at once.
    private func finalizingIsNeeded() -> Bool {
        guard let checkout, LaunchctlClient(checkout: checkout).isManaged,
              case .existing = installationAssessment, !migrationBlocked,
              !profileAwaitingSignIn, !setupAwaitingSignIn,
              let resources = Bundle.main.resourceURL, let build = AppBuild.number else { return false }
        return AutoRuntimeUpdater(service: LiveMigrationChecks().runtimeUpdateService(), appBuild: build,
                                  appVersion: AppBuild.version)
            .needsUpdate(bundled: resources.appendingPathComponent("runtime"))
    }

    private func finalizingChanged(_ state: FinalizingState) {
        guard finalizing != nil else { return }
        finalizing = state
        if state.phase == .finished {
            // Let the full bar be seen for a moment, then open the app.
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                if self?.finalizing?.phase == .finished { self?.finalizing = nil }
            }
        }
    }

    func dismissFinalizing() {
        guard let state = finalizing, state.canContinue else { return }
        finalizing = nil
    }

    private func runFinalizing(_ run: FinalizingUpdate) async {
        guard let resources = Bundle.main.resourceURL, let build = AppBuild.number else { finalizing = nil; busy = false; return }
        busy = true
        let bundle = resources.appendingPathComponent("runtime")
        let version = AppBuild.version
        // Overall limit: after this the screen offers Continue even if the update is still finishing.
        let limit = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(FinalizingUpdate.defaultTimeout * 1_000_000_000))
            if !Task.isCancelled { run.timeOut() }
        }
        let report: AutoRuntimeReport = await Task.detached(priority: .userInitiated) {
            let updater = AutoRuntimeUpdater(service: LiveMigrationChecks().runtimeUpdateService(progress: run.progress),
                                             appBuild: build, appVersion: version)
            return run.run(updater: updater, bundled: bundle)
        }.value
        limit.cancel()
        // The screen was only for an update that really ran; a postponed or unneeded one just opens the app.
        if report.outcome == .notReady || report.outcome == .notNeeded || report.outcome == .upToDate {
            finalizing = nil
        }
        finishAutoRuntime(report)
        busy = false
        await refresh()
    }

    private func applyInstallation(_ assessment: InstallationAssessment) {
        installationAssessment = assessment
        checkout = nil
        migrationBlocked = false
        runtimeRecovery = false
        profileRecovery = false
        setupRecovery = false
        recoveryActionAvailable = false
        if case .existing(let path) = assessment { checkout = path }
        if checkout == nil {
            status = nil
            history = nil
            refreshedAt = nil
            installationMessage = nil
        }
        if case .recovery(let recovery) = assessment {
            migrationBlocked = true
            switch recovery {
            case .migration:
                recoveryActionAvailable = true
                migrationMessage = "An interrupted migration requires recovery before monitoring controls or settings can be used."
            case .runtimeUpdate:
                runtimeRecovery = true
                recoveryActionAvailable = true
                migrationMessage = "An interrupted runtime update requires recovery before monitoring controls or settings can be used."
            case .profileSwitch:
                profileRecovery = true
                recoveryActionAvailable = true
                migrationMessage = "An interrupted profile switch requires recovery before monitoring controls or settings can be used."
            case .freshSetup:
                setupRecovery = true
                recoveryActionAvailable = true
                migrationMessage = "First-time setup was interrupted. Resume setup or review the retained files before continuing."
            case .uninstall:
                migrationMessage = "Removal was interrupted. Resume it before using the app."
            case .needsReview:
                migrationMessage = "The recovery state cannot be verified. Monitoring controls and settings are disabled."
            }
        }
    }

    private func reassessInstallation() {
        let defaults = UserDefaults.standard
        let inspector = InstallationInspector(home: FileManager.default.homeDirectoryForCurrentUser,
            savedPath: defaults.string(forKey: "checkoutPath"),
            managedAdoptionApplied: defaults.bool(forKey: "managedAdoptionApplied"))
        applyInstallation(inspector.inspect())
        profileAwaitingSignIn = (try? LiveMigrationChecks().profileSwitchService().journal()?.state) == "awaiting_sign_in"
        setupAwaitingSignIn = (try? LiveMigrationChecks().freshSetupService().journal()?.state) == "awaiting_sign_in"
        if (profileAwaitingSignIn || setupAwaitingSignIn) && migrationMessage == nil {
            migrationMessage = "Sign in to Snapchat, then continue setup."
        }
        if let checkout, LaunchctlClient(checkout: checkout).isManaged {
            let client = LaunchctlClient(checkout: checkout)
            usesManagedProfile = (try? client.chromeProfilePath()) == checkout.appendingPathComponent("chrome-profile").path
        } else { usesManagedProfile = false }
    }

    static func isCheckout(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.appendingPathComponent("helper/cli.js").path) ||
            (url.standardizedFileURL == FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/SnapchatNotify").standardizedFileURL &&
             FileManager.default.fileExists(atPath: url.appendingPathComponent("runtime/helper/cli.js").path))
    }

    func chooseCheckout() {
        guard !fixtureMode, !busy, !migrationBlocked else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = "Select the folder containing your existing Snapchat Notify setup. Its files remain in place."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard Self.isCheckout(url) else {
            let alert = NSAlert()
            alert.messageText = "Setup not found"
            alert.informativeText = "Select the folder containing your existing Snapchat Notify setup."
            alert.runModal()
            return
        }
        let assessment = InstallationInspector(home: FileManager.default.homeDirectoryForCurrentUser,
                                               savedPath: url.path, managedAdoptionApplied: true).inspect()
        let accepted: Bool
        switch assessment {
        case .existing(let path), .incomplete(.some(let path)):
            accepted = path.path == url.standardizedFileURL.path
        default:
            accepted = false
        }
        guard accepted else {
            let alert = NSAlert()
            alert.messageText = "Setup needs review"
            alert.informativeText = "The selected folder conflicts with other setup or recovery information. Nothing was changed."
            alert.runModal()
            return
        }
        guard url.standardizedFileURL == checkout?.standardizedFileURL || confirmDiscardSettings() else { return }
        applyInstallation(assessment)
        UserDefaults.standard.set(url.path, forKey: "checkoutPath")
        UserDefaults.standard.set(true, forKey: "managedAdoptionApplied")
        status = nil
        history = nil
        loadedSettings = nil
        configuredTargets = []
        Task { await refresh() }
    }

    func confirmDiscardSettings() -> Bool {
        guard pendingSettings != nil else { return true }
        let alert = NSAlert()
        alert.messageText = "Discard unapplied settings?"
        alert.informativeText = "Your unapplied changes will be lost."
        alert.addButton(withTitle: "Keep editing")
        alert.addButton(withTitle: "Discard")
        guard alert.runModal() == .alertSecondButtonReturn else { return false }
        pendingSettings = nil
        return true
    }

    func refresh() async {
        guard !refreshing, let checkout else { return }
        refreshing = true
        defer { refreshing = false }
        let filter = filter
        let newestFirst = newestFirst
        let fixture = fixtureMode
        let fixtureState = fixtureState
        let result = await Task.detached(priority: .utility) {
            let probes = Probes()
            let agents: AgentStates
            let endpoint: Availability
            if fixture {
                agents = AgentStates(chrome: .available, watcher: .available)
                endpoint = fixtureState == "down" ? .unavailable : .available
            } else {
                agents = probes.agents()
                endpoint = await probes.endpoint()
            }
            let fixtureNow: Date? = {
                guard fixture,
                      let data = try? Data(contentsOf: checkout.appendingPathComponent("helper/data/monitor-state.json")),
                      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let stamp = object["updated_at"] as? String else { return nil }
                return parseDate(stamp)
            }()
            let state = StateReader().read(checkout: checkout, agents: agents, endpoint: endpoint, now: fixtureNow ?? Date(),
                pidCheck: { fixture ? .available : StateReader.processLiveness($0) })
            let history: Result<HistorySnapshot, Error>
            let installation: String?
            if fixture { installation = "Fixture: agent installation is simulated." }
            else {
                do {
                    let client = LaunchctlClient(checkout: checkout)
                    installation = try Agent.allCases.allSatisfy { try client.installed($0) } ? nil :
                        "Not installed for this checkout. Run node helper/cli.js install-agent in Terminal."
                } catch { installation = error.localizedDescription }
            }
            do {
                history = .success(try HistoryReader().read(database: checkout.appendingPathComponent("helper/data/history.sqlite"),
                                                           contactsDatabase: checkout.appendingPathComponent("helper/data/contacts.sqlite"),
                                                           filter: filter, newestFirst: newestFirst))
            } catch { history = .failure(error) }
            let discovery: Result<DiscoveryStatus, Error>? = fixture ? nil :
                Result { try DiscoveryStatus.read(dataDirectory: checkout.appendingPathComponent("helper/data")) }
            let recovery: BrowserRecoveryNotice? = fixture ? nil :
                BrowserRecoveryNotice.read(dataDirectory: checkout.appendingPathComponent("helper/data"))
            let autoRuntime: AutoRuntimeNotice? = {
                guard !fixture, LaunchctlClient(checkout: checkout).isManaged, let build = AppBuild.number else { return nil }
                return AutoRuntimeNotice.read(root: checkout, appBuild: build)
            }()
            return (state, history, installation, discovery, recovery, autoRuntime)
        }.value
        guard self.checkout == checkout else { return }
        status = result.0
        installationMessage = result.2
        browserRecovery = result.4
        autoRuntime = result.5
        if let discovery = result.3 {
            switch discovery {
            case .success(let value): discoveryStatus = value; discoveryUnavailable = false
            case .failure: discoveryUnavailable = true
            }
        }
        switch result.1 {
        case .success(let value): history = value; historyError = nil
        case .failure(let error): history = nil; historyError = error.localizedDescription
        }
        refreshedAt = Date()
        reloadConfiguredTargets()
        if !fixtureMode && !busy && (contactsRefreshedAt == nil || Date().timeIntervalSince(contactsRefreshedAt!) >= 30) {
            await refreshContacts()
        }
    }

    var selectedContactName: String {
        WatchedPeople.names(targets: configuredTargets, contacts: contacts?.contacts ?? []).first ?? "Target"
    }

    var watchedPeopleNames: [String] {
        WatchedPeople.names(targets: configuredTargets, contacts: contacts?.contacts ?? [])
    }

    var pendingWatchedPeople: [WatchedPeople.Pending] {
        WatchedPeople.pending(targets: configuredTargets, contacts: contacts?.contacts ?? [])
    }

    func reloadConfiguredTargets() {
        guard let checkout, !fixtureMode else { configuredTargets = []; return }
        configuredTargets = (try? SettingsStore(checkout: checkout).load().initial.targets) ?? []
    }

    var discoveryActive: Bool {
        guard let discovery = discoveryStatus, discovery.active, let expires = discovery.expires else { return false }
        return Date().timeIntervalSince1970 * 1000 < expires
    }

    var fixtureAppearance: ColorScheme? {
        guard fixtureMode else { return nil }
        switch ProcessInfo.processInfo.environment["SNAP_NOTIFY_FIXTURE_APPEARANCE"] {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }

    var overviewNeedsAttention: Bool {
        migrationBlocked || migrationDiagnostic != nil || runtimeDiagnostic != nil ||
            (!fixtureMode && installationMessage != nil) || operationNeedsAttention ||
            settingsLocalError || settingsDiagnostic != nil || historyError != nil ||
            contactsError != nil || discoveryUnavailable || browserRecoveryFailed || autoRuntimeFailed ||
            ["Shortcut: Failed", "Shortcut: Timed out", "Shortcut: State error"]
                .contains(history?.lastShortcutResult?.label ?? "") ||
            ["Gap alert failed", "Gap alert timed out"]
                .contains(history?.health.first(where: { $0.label.hasPrefix("Gap alert") })?.label ?? "")
    }

    var autoRuntimeFailed: Bool {
        guard let notice = autoRuntime else { return false }
        return notice.kind == .failed
    }

    /// Applies the bundled runtime by itself the first time a new build runs, through the same safe path as the
    /// manual runtime update (backup, validation, swap, health check, rollback). It never runs during setup, a
    /// pending recovery or another operation, and tries at most once per bundled runtime.
    func autoUpdateRuntimeIfNeeded() async {
        guard !autoRuntimeConcluded, !fixtureMode, finalizing?.phase != .running, finalizing?.phase != .timedOut else { return }
        guard let checkout, LaunchctlClient(checkout: checkout).isManaged else {
            autoRuntimeStatus = "Not applicable: no managed setup is selected."
            return
        }
        guard let resources = Bundle.main.resourceURL, let build = AppBuild.number else {
            autoRuntimeStatus = "Not applicable: this copy of the app has no build number (a development run)."
            return
        }
        guard case .existing = installationAssessment else {
            autoRuntimeStatus = "Waiting: the setup is not complete or needs review."
            return
        }
        if migrationBlocked { autoRuntimeStatus = "Waiting: an earlier update or move needs recovery first."; return }
        if profileAwaitingSignIn || setupAwaitingSignIn || setupFinishing {
            autoRuntimeStatus = "Waiting: setup or a Chrome profile switch is not finished."
            return
        }
        if busy || contactsLoading { autoRuntimeStatus = "Waiting: another operation is running; it will check again."; return }
        guard Date().timeIntervalSince(autoRuntimeLastCheck) >= 60 else { return }
        autoRuntimeLastCheck = Date()
        busy = true
        let bundle = resources.appendingPathComponent("runtime")
        let version = AppBuild.version
        // Same priority as the manual update: its health probe waits on another task and must not be starved.
        let report: AutoRuntimeReport = await Task.detached(priority: .userInitiated) {
            AutoRuntimeUpdater(service: LiveMigrationChecks().runtimeUpdateService(), appBuild: build, appVersion: version)
                .evaluate(bundled: bundle)
        }.value
        finishAutoRuntime(report)
        busy = false
        await refresh()
    }

    /// Records what an automatic update decided (Diagnostics line, recovery state), for both the background check
    /// and the "Finalizing update" screen, so the two stay consistent.
    private func finishAutoRuntime(_ report: AutoRuntimeReport) {
        let outcome = report.outcome
        autoRuntimeChecks += 1
        autoRuntimeStatus = "\(report.reason) (check \(autoRuntimeChecks), \(Date().formatted(date: .omitted, time: .shortened)))"
        if outcome != .notReady { autoRuntimeConcluded = true }
        var attempted = false
        switch outcome {
        case .updated, .failed: attempted = true
        default: break
        }
        if attempted {
            do {
                let state = try LiveMigrationChecks().runtimeUpdateService().journal()?.state
                runtimeRecovery = state == "pending"
                migrationBlocked = runtimeRecovery || migrationBlocked
            } catch {
                runtimeRecovery = true
                migrationBlocked = true
            }
            reassessInstallation()
            contactsRefreshedAt = nil
        }
        runtimePreview = nil
    }

    var browserRecoveryFailed: Bool {
        guard let notice = browserRecovery else { return false }
        return notice.kind == .failed
    }

    /// Manual version of the automatic crash recovery: stop monitoring, move Chrome's cache folders into a backup
    /// folder (nothing is deleted, sign-in is untouched), then start monitoring again.
    func clearBrowserCache() async {
        guard !busy, !migrationBlocked, let checkout else { return }
        guard !fixtureMode else { operationMessage = "Controls are disabled in fixture mode."; return }
        let alert = NSAlert()
        alert.messageText = "Clear browser cache?"
        alert.informativeText = "Monitoring stops briefly. Chrome's cache folders are moved into a backup folder inside the app's data folder; nothing is deleted and you stay signed in."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Clear cache")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        busy = true
        operationMessage = nil
        operationNeedsAttention = false
        let outcome: (String, Bool) = await Task.detached(priority: .userInitiated) {
            let client = LaunchctlClient(checkout: checkout)
            guard client.isManaged, (try? client.chromeProfilePath()) == checkout.appendingPathComponent("chrome-profile").path else {
                return ("The browser cache can only be cleared for the app's own Chrome profile.", true)
            }
            let previous = WatcherSnapshot(checkout: checkout)
            let started = Date()
            let controller = AgentController(client: client, verifyWatcher: {
                try WatcherSnapshot.waitForRestart(checkout: checkout, previous: previous, started: started)
            })
            var message = ""
            var failed = false
            do {
                try controller.stop()
                let deadline = Date().addingTimeInterval(20)
                while await Probes().endpoint() != .unavailable {
                    if Date() >= deadline { throw ControlError.failed("Chrome is still running, so nothing was moved.") }
                    try? await Task.sleep(nanoseconds: 500_000_000)
                }
                let moved = try BrowserCacheBackup.move(root: checkout)
                message = moved == 0 ? "No browser cache folders were found." :
                    "Moved \(moved) browser cache folder(s) to a backup."
            } catch {
                message = error.localizedDescription
                failed = true
            }
            do {
                try controller.start()
                message += " Agents loaded. Check the dashboard for connection status."
            } catch {
                message += " Monitoring could not be started: \(error.localizedDescription)"
                failed = true
            }
            return (message, failed)
        }.value
        operationMessage = outcome.0
        operationNeedsAttention = outcome.1
        busy = false
        await refresh()
    }

    func refreshContacts() async {
        guard !fixtureMode, !contactsLoading, !busy, let checkout else { return }
        contactsLoading = true
        defer { contactsLoading = false }
        contactsRefreshedAt = Date()
        let result: (Result<ContactsSnapshot, Error>, Result<DiscoveryStatus, Error>?) = await Task.detached(priority: .utility) {
            let client = ContactsClient(checkout: checkout)
            let contacts = Result { try client.list() }
            if case .success = contacts { return (contacts, nil) }
            return (contacts, Result { try client.discoveryStatus() })
        }.value
        guard self.checkout == checkout else { return }
        switch result.0 {
        case .success(let value):
            contacts = value
            contactsError = nil
            discoveryStatus = value.discovery
            discoveryUnavailable = false
        case .failure(let error):
            contacts = nil
            contactsError = error is ContactsError ? error.localizedDescription : "Contacts are unavailable."
            if case .success(let status) = result.1 {
                discoveryStatus = status
                discoveryUnavailable = false
            } else { discoveryUnavailable = true }
        }
    }

    func runContacts(_ operation: String, handle: String? = nil, name: String? = nil, minutes: Int? = nil) async {
        guard !busy, !contactsLoading else {
            contactsError = "Contacts are busy. Please retry."
            return
        }
        guard !fixtureMode, !migrationBlocked, let checkout else {
            contactsError = "Contacts cannot be changed while controls are unavailable."
            return
        }
        busy = true
        contactsError = nil
        let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            Result {
                let client = ContactsClient(checkout: checkout)
                switch operation {
                case "start": try client.start(minutes: minutes ?? 0)
                case "stop": try client.stop()
                case "nickname": try client.nicknameCurrent(name ?? "")
                case "rename": try client.rename(handle: handle ?? "", name: name ?? "")
                case "forget": try client.forget(handle: handle ?? "")
                case "forget-all": try client.forgetAll()
                default: throw ContactsError.invalid
                }
            }
        }.value
        busy = false
        await refreshContacts()
        if case .failure(let error) = result {
            contactsError = error is ContactsError ? error.localizedDescription : "Contacts operation failed."
        }
    }

    func runControl(_ action: String) async {
        guard !busy, !migrationBlocked, let checkout else { return }
        guard !fixtureMode else { operationMessage = "Controls are disabled in fixture mode."; return }
        busy = true
        operationMessage = nil
        operationNeedsAttention = false
        var outcome: (String, Bool)
        if action == "open" {
            outcome = await Task.detached(priority: .userInitiated) {
                do {
                    let browser = LoopbackBrowser(client: LaunchctlClient(checkout: checkout))
                    return (try await OpenWebController().open(using: browser), false)
                } catch { return (error.localizedDescription, true) }
            }.value
        } else {
            outcome = await Task.detached(priority: .userInitiated) {
                do {
                    let previous = WatcherSnapshot(checkout: checkout)
                    let started = Date()
                    let controller = AgentController(client: LaunchctlClient(checkout: checkout), verifyWatcher: {
                        try WatcherSnapshot.waitForRestart(checkout: checkout, previous: previous, started: started)
                    })
                    switch action {
                    case "start": try controller.start(); return ("Agents loaded. Check the dashboard for connection status.", false)
                    case "stop": try controller.stop(); return ("Agents unloaded. Monitoring is off until started or next login.", false)
                    case "restart": try controller.restart(); return ("Agents restarted; a new watcher heartbeat was observed. Check connection status.", false)
                    default: return ("Unknown action.", true)
                    }
                } catch { return ("\(error.localizedDescription) Check current agent status; an earlier step may have completed.", true) }
            }.value
        }
        if action == "restart" && !outcome.1 {
            let recovered = await Task.detached(priority: .utility) {
                let deadline = Date().addingTimeInterval(30)
                repeat {
                    let probes = Probes()
                    let agents = probes.agents()
                    let endpoint = await probes.endpoint()
                    let state = StateReader().read(checkout: checkout, agents: agents, endpoint: endpoint)
                    if state.overall.level == .healthy { return true }
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                } while Date() < deadline
                return false
            }.value
            outcome = recovered ? ("Agents restarted; watcher heartbeat and monitor checks recovered. Delivery remains unverified.", false) :
                ("Watcher restarted, but monitoring recovery was not verified within 30 seconds. Check the dashboard.", true)
        }
        operationMessage = outcome.0
        operationNeedsAttention = outcome.1
        busy = false
        await refresh()
    }

    func applySettings(_ document: ConfigDocument, draft: SettingsDraft) async -> Bool {
        guard !busy, !contactsLoading, !migrationBlocked, let checkout else { return false }
        guard !fixtureMode else { operationMessage = "Saving is disabled in fixture mode."; return false }
        busy = true
        operationMessage = nil
        operationNeedsAttention = false
        settingsDiagnostic = nil
        let (outcome, diagnostic): (Result<Void, Error>, String?) = await Task.detached(priority: .userInitiated) {
            var stage = "ownership"
            var node = "Unavailable"
            var pathMatch = "Not checked"
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            func safePath(_ path: String) -> String {
                var value = path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
                value = value.replacingOccurrences(of: #"(?i)[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"#,
                                                    with: "[redacted]", options: .regularExpression)
                return String(String.UnicodeScalarView(value.unicodeScalars.filter {
                    !CharacterSet.controlCharacters.contains($0)
                }).prefix(512))
            }
            let plist = safePath(home + "/Library/LaunchAgents/\(Agent.watcher.rawValue).plist")
            do {
                let client = LaunchctlClient(checkout: checkout)
                guard try client.installed(.watcher) else {
                    throw ControlError.unavailable("Watcher agent is not installed for this checkout.")
                }
                stage = "launchctl_path"
                pathMatch = "Failed, unavailable, or not loaded"
                guard try client.loaded(.watcher) else { throw ControlError.unavailable("Watcher agent is not loaded. Start monitoring before applying settings.") }
                pathMatch = "Matched"
                stage = "node_path"
                let executable = try client.nodePath()
                node = safePath(URL(fileURLWithPath: executable).resolvingSymlinksInPath().path)
                stage = "candidate"
                try SettingsStore(checkout: checkout).applySelection(document: document, draft: draft,
                    resolve: { handle, label in
                        stage = "contact"
                        return try ContactsClient(checkout: checkout).resolveForSettings(handle: handle, expectedName: label)
                    },
                    pin: { handle in try ContactsClient(checkout: checkout).pin(handle: handle) },
                    validateBackend: {
                        stage = "validation"
                        return try BackendValidator().validate(node: executable, checkout: checkout, candidate: $0,
                                                               helperDirectory: client.helperDirectory)
                    },
                    restart: {
                        stage = "restart"
                        let previous = WatcherSnapshot(checkout: checkout)
                        let started = Date()
                        try AgentController(client: client, verifyWatcher: {
                            try WatcherSnapshot.waitForRestart(checkout: checkout, previous: previous, started: started)
                        }).restartWatcher()
                    })
                return (.success(()), nil)
            } catch {
                let failure = error as? ValidationFailure
                let code = failure?.code ?? (error as? ControlError)?.diagnosticCode ?? stage
                let report = """
                Settings diagnostic
                Reason code: \(code)
                Watcher plist: \(plist)
                Loaded plist path match: \(pathMatch)
                Resolved Node: \(node)
                Node exit code: \(failure?.exitCode.map(String.init) ?? "Unavailable")
                stdout: \(failure?.stdoutSummary ?? "Unavailable")
                stderr: \(failure?.stderrSummary ?? "Unavailable")
                Output contents are withheld to protect private data.
                """
                return (.failure(error), report)
            }
        }.value
        settingsDiagnostic = diagnostic
        busy = false
        contactsRefreshedAt = nil
        await refresh()
        switch outcome {
        case .success: operationMessage = "Settings applied; watcher restarted with a new heartbeat."; return true
        case .failure(let error): operationMessage = error.localizedDescription; operationNeedsAttention = true; return false
        }
    }

    func runMigration(recover: Bool) async {
        guard !busy, !contactsLoading, !fixtureMode, recover || (!migrationBlocked && checkout != nil) else { return }
        guard confirmDiscardSettings() else { return }
        guard let resources = Bundle.main.resourceURL else { migrationMessage = "Bundled runtime is unavailable."; return }
        busy = true
        migrationMessage = nil
        migrationDiagnostic = nil
        let source = checkout
        if !recover { UserDefaults.standard.set(false, forKey: "managedAdoptionApplied") }
        let bundle = resources.appendingPathComponent("runtime")
        let result: Result<MigrationJournal?, Error> = await Task.detached(priority: .userInitiated) {
            let service = LiveMigrationChecks().service()
            do {
                if recover { try service.recover() }
                else if let source { try service.migrate(source: source, bundled: bundle) }
                return .success(try service.journal())
            } catch { return .failure(error) }
        }.value
        let service = LiveMigrationChecks().service()
        do {
            let journal = try service.journal()
            migrationBlocked = journal?.state == "pending"
            if journal?.state == "complete" {
                self.checkout = service.destination
                UserDefaults.standard.set(service.destination.path, forKey: "checkoutPath")
                UserDefaults.standard.set(true, forKey: "managedAdoptionApplied")
            } else if journal?.state == "rolled_back", let source = journal?.source {
                self.checkout = URL(fileURLWithPath: source, isDirectory: true)
                UserDefaults.standard.set(source, forKey: "checkoutPath")
            }
        } catch { migrationBlocked = true }
        reassessInstallation()
        switch result {
        case .success(let journal):
            migrationMessage = journal?.state == "complete" ?
                "Migration complete. The original checkout and its data remain in place." :
                "Original agents were restored. Managed files and backups were retained."
        case .failure(let error):
            if error is MigrationError || error is ControlError || error is RuntimeError || error is ValidationFailure {
                migrationMessage = error.localizedDescription
            } else { migrationMessage = "Migration could not complete because of a local file or command error." }
            migrationDiagnostic = "Migration diagnostic\n\(migrationMessage ?? "Unknown failure")\nJournal: \(migrationBlocked ? "recovery required" : "not pending")\nRaw command output and configuration values are withheld."
        }
        busy = false
        await refresh()
    }

    func prepareRuntimeUpdate() async -> Bool {
        guard !busy, !contactsLoading, !fixtureMode, !migrationBlocked, let checkout,
              LaunchctlClient(checkout: checkout).isManaged,
              let resources = Bundle.main.resourceURL else { return false }
        busy = true
        runtimePreview = nil
        runtimeDiagnostic = nil
        let bundle = resources.appendingPathComponent("runtime")
        let result: Result<RuntimeUpdatePreview, Error> = await Task.detached(priority: .userInitiated) {
            Result { try LiveMigrationChecks().runtimeUpdateService().preview(bundled: bundle) }
        }.value
        busy = false
        switch result {
        case .success(let preview):
            runtimePreview = preview
            return true
        case .failure(let error):
            let reason = error is MigrationError || error is ControlError || error is RuntimeError || error is HistoryBackupError
                ? error.localizedDescription : "A local file or command operation failed."
            migrationMessage = "Runtime update preview failed: \(reason)"
            runtimeDiagnostic = "Runtime update diagnostic\n\(migrationMessage ?? "Unknown failure")\nRaw command output and configuration values are withheld."
            return false
        }
    }

    func runRuntimeUpdate(recover: Bool) async {
        guard !busy, !contactsLoading, !fixtureMode, recover || (!migrationBlocked && runtimePreview != nil),
              let resources = Bundle.main.resourceURL else { return }
        busy = true
        migrationMessage = nil
        runtimeDiagnostic = nil
        let approved = runtimePreview
        let bundle = resources.appendingPathComponent("runtime")
        let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            Result {
                let service = LiveMigrationChecks().runtimeUpdateService()
                if recover { try service.recover() }
                else if let approved { try service.update(bundled: bundle, approved: approved) }
            }
        }.value
        do {
            let state = try LiveMigrationChecks().runtimeUpdateService().journal()?.state
            let migrationState = try LiveMigrationChecks().service().journal()?.state
            runtimeRecovery = state == "pending"
            migrationBlocked = runtimeRecovery || migrationState == "pending"
        } catch {
            runtimeRecovery = true
            migrationBlocked = true
        }
        reassessInstallation()
        switch result {
        case .success:
            migrationMessage = recover ? "The previous runtime and agents were restored; backups were retained." :
                "Runtime updated; the existing agents restarted and monitoring recovered. Backups were retained."
        case .failure(let error):
            let reason = error is MigrationError || error is ControlError || error is RuntimeError ||
                error is HistoryBackupError || error is ValidationFailure ? error.localizedDescription :
                "A local file or command operation failed."
            migrationMessage = reason
            runtimeDiagnostic = "Runtime update diagnostic\n\(reason)\nJournal: \(runtimeRecovery ? "recovery required" : "not pending")\nRaw command output and configuration values are withheld."
        }
        runtimePreview = nil
        busy = false
        contactsRefreshedAt = nil
        await refresh()
    }

    func runProfileSwitch(_ action: String) async {
        guard !busy, !contactsLoading, !fixtureMode,
              action == "recover" || !migrationBlocked else { return }
        guard confirmDiscardSettings() else { return }
        busy = true
        migrationMessage = nil
        setupCheckMessage = nil
        let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            Result {
                let service = LiveMigrationChecks().profileSwitchService()
                switch action {
                case "switch": try service.switchProfile()
                case "finish": try service.completeAfterSignIn()
                case "recover": try service.recover()
                default: throw MigrationError.refused("Unknown profile operation.")
                }
            }
        }.value
        reassessInstallation()
        if action == "switch" || action == "recover" { setupConnectionChecked = false }
        switch result {
        case .success:
            if action == "finish" && setupFinishing, case .existing = installationAssessment {
                setupFinishedScreen = true
            }
            if action == "switch" {
                migrationMessage = "The new browser is ready. Sign in to Snapchat and continue setup. The old browser profile remains untouched."
            } else if action == "finish" {
                migrationMessage = "The page hook is responding. Sign-in and delivery cannot be independently verified. If no person is selected, add someone in People or Settings to start watching. The old profile remains untouched."
            } else {
                migrationMessage = "The previous profile and agents were restored. Both profiles and backups were retained."
            }
        case .failure(let error):
            migrationMessage = error is MigrationError || error is ControlError || error is RuntimeError
                ? error.localizedDescription : "The profile operation could not complete because of a local file or command error."
            setupCheckMessage = action == "finish" ?
                "Setup couldn't finish yet. Make sure Snapchat is open, then try again." :
                "We couldn't complete that step. Your files have been kept. Review setup details before trying again."
        }
        busy = false
        await refresh()
    }

    func runFreshSetup(_ action: String) async {
        guard !busy, !contactsLoading, !fixtureMode,
              action == "resume" || !migrationBlocked else { return }
        guard let resources = Bundle.main.resourceURL else { migrationMessage = "Bundled runtime is unavailable."; return }
        let savedPath = UserDefaults.standard.string(forKey: "checkoutPath")
        let adopted = UserDefaults.standard.bool(forKey: "managedAdoptionApplied")
        busy = true
        migrationMessage = nil
        setupCheckMessage = nil
        let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            Result {
                let service = LiveMigrationChecks().freshSetupService()
                switch action {
                case "setup": try service.provision(bundled: resources.appendingPathComponent("runtime"),
                                                     savedPath: savedPath, managedAdoptionApplied: adopted)
                case "resume": try service.resume()
                case "finish": try service.completeAfterSignIn()
                default: throw MigrationError.refused("Unknown setup operation.")
                }
            }
        }.value
        reassessInstallation()
        if action != "finish" { setupConnectionChecked = false }
        if case .success = result, action != "finish", let checkout {
            UserDefaults.standard.set(checkout.path, forKey: "checkoutPath")
            UserDefaults.standard.set(true, forKey: "managedAdoptionApplied")
        }
        switch result {
        case .success:
            if action == "finish" && setupFinishing, case .existing = installationAssessment {
                setupFinishedScreen = true
            }
            migrationMessage = action == "finish" ? "The page hook is responding. Sign-in and delivery cannot be independently verified. If no person is selected, add someone in People or Settings to start watching." :
                "Setup is ready. Open Snapchat and sign in, then continue setup."
        case .failure(let error):
            migrationMessage = error is MigrationError || error is ControlError || error is RuntimeError || error is ValidationFailure
                ? error.localizedDescription : "Setup could not complete because of a local file or command error. Existing files were retained."
            setupCheckMessage = action == "finish" ?
                "Setup couldn't finish yet. Make sure Snapchat is open, then try again." :
                "We couldn't complete that step. Your files have been kept. Review setup details before trying again."
        }
        busy = false
        await refresh()
    }

    func checkSetupConnection() async {
        guard !busy, !contactsLoading, !fixtureMode, !migrationBlocked, let checkout else { return }
        busy = true
        setupCheckMessage = nil
        let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            Result { try LiveMigrationChecks().requireSetupReady(checkout) }
        }.value
        busy = false
        switch result {
        case .success:
            setupConnectionChecked = true
            await refresh()
            await refreshContacts()
        case .failure:
            setupCheckMessage = "We couldn't check the connection yet. Make sure Snapchat is open, then try again."
        }
    }

    func stopSetupDiscovery() async -> Bool {
        guard !fixtureMode else { return true }
        let checkout = checkout ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/SnapchatNotify").standardizedFileURL
        busy = true
        let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            Result {
                let client = ContactsClient(checkout: checkout)
                try client.stopAndVerifyDiscovery()
            }
        }.value
        busy = false
        switch result {
        case .success:
            await refreshContacts()
            return true
        case .failure:
            setupCheckMessage = "Couldn't stop finding people. Please try again before leaving setup."
            return false
        }
    }

    func finishGuidedSetup() async {
        guard !busy, !contactsLoading, !migrationBlocked else { return }
        setupCheckMessage = nil
        guard await stopSetupDiscovery() else { return }
        setupFinishing = true
        if setupAwaitingSignIn {
            await runFreshSetup("finish")
        } else if profileAwaitingSignIn {
            await runProfileSwitch("finish")
        } else {
            setupFinishing = false
            setupCheckMessage = "Setup is no longer ready to finish. Please try again."
            return
        }
        setupFinishing = false
    }

    func stageManualPerson(uuid: String, name: String) throws {
        guard let checkout, !busy, !contactsLoading, !fixtureMode, !migrationBlocked else {
            throw SettingsError.invalid("People cannot be changed right now.")
        }
        let document: ConfigDocument
        var draft: SettingsDraft
        if let pending = pendingSettings, pending.checkout == checkout {
            document = pending.document
            draft = pending.draft
        } else {
            document = try SettingsStore(checkout: checkout).load()
            draft = document.initial
        }
        draft.targets.append(WatchedTarget(uuid: uuid.trimmingCharacters(in: .whitespacesAndNewlines),
                                          displayName: name.trimmingCharacters(in: .whitespacesAndNewlines), confirmed: true))
        _ = try document.reviewChanges(draft)
        pendingSettings = (checkout, document, draft)
        settingsRevision += 1
    }

    func selectSetupPerson(_ contact: Contact) async -> Bool {
        guard let checkout, !busy, !contactsLoading else { return false }
        setupCheckMessage = nil
        do {
            let document = try SettingsStore(checkout: checkout).load()
            var draft = document.initial
            draft.targets.append(WatchedTarget(uuid: "", displayName: contact.displayName,
                                                confirmed: true, handle: contact.handle))
            return await applySettings(document, draft: draft)
        } catch {
            setupCheckMessage = "We couldn't save that person. Try again."
            return false
        }
    }

    func saveSetupShortcut(_ name: String) async -> Bool {
        guard let checkout, !busy, !contactsLoading, !migrationBlocked else { return false }
        setupCheckMessage = nil
        do {
            let document = try SettingsStore(checkout: checkout).load()
            let draft = try GuidedSetupShortcut.draft(document: document, name: name,
                                                       freshSetup: setupAwaitingSignIn)
            guard await applySettings(document, draft: draft) else {
                setupCheckMessage = "We couldn't save the Shortcut. \(operationMessage ?? "Try again.")"
                return false
            }
            return true
        } catch {
            setupCheckMessage = error is SettingsError ? error.localizedDescription :
                "We couldn't load your settings. Try again."
            return false
        }
    }

    func exportSettings() {
            guard let checkout else { uninstallError = "Settings are unavailable."; return }
            do {
                let data = try SettingsExport.redacted(SettingsStore(checkout: checkout).load().initial)
                let panel = NSSavePanel()
                panel.nameFieldStringValue = "Snapchat Notify settings.json"
                panel.message = "This file contains basic switches, activity types and timing settings, not people, names, IDs, Shortcut or script names, or passwords. It cannot restore your complete setup."
                guard panel.runModal() == .OK, let url = panel.url else { return }
                let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
                guard fd >= 0 else { throw ControlError.failed("Choose a new file name; existing files are not replaced.") }
                let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                defer { try? output.close() }
                try output.write(contentsOf: data)
                try output.synchronize()
                uninstallError = nil
            } catch {
                uninstallError = error.localizedDescription
            }
        }

    func uninstall() async {
            guard !busy, !contactsLoading, !fixtureMode,
                  installationAssessment == .recovery(.uninstall) || (managedUninstallAvailable && !migrationBlocked) else { return }
            guard confirmDiscardSettings() else { return }
            busy = true
            uninstallRunning = true
            uninstallError = nil
            let remoteCheckout = checkout
            let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
                Result {
                    if let remoteCheckout { RemoteAdminClient(checkout: remoteCheckout).shutDownForRemoval() }
                    let checks = LiveMigrationChecks()
                    let service = ManagedUninstall(captureProcesses: checks.captureProcesses, verifyStopped: checks.verifyStopped)
                    try service.remove()
                }
            }.value
            switch result {
            case .success:
                if let identifier = Bundle.main.bundleIdentifier {
                    UserDefaults.standard.removePersistentDomain(forName: identifier)
                    guard UserDefaults.standard.synchronize() else {
                        uninstallError = "App preferences could not be cleared. Resume removal to retry."
                        reassessInstallation()
                        busy = false
                        uninstallRunning = false
                        return
                    }
                } else {
                    uninstallError = "App preferences could not be identified. Resume removal to retry."
                    reassessInstallation()
                    busy = false
                    uninstallRunning = false
                    return
                }
                let finishing: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
                    Result {
                        let checks = LiveMigrationChecks()
                        try ManagedUninstall(captureProcesses: checks.captureProcesses, verifyStopped: checks.verifyStopped).finish()
                    }
                }.value
                switch finishing {
                case .success:
                    checkout = nil
                    status = nil
                    pendingSettings = nil
                    uninstallComplete = true
                case .failure(let error):
                    uninstallError = error.localizedDescription
                    reassessInstallation()
                }
            case .failure(let error):
                uninstallError = error.localizedDescription
                reassessInstallation()
            }
            if let uninstallError {
                operationNeedsAttention = true
                operationMessage = uninstallError
            }
            busy = false
            uninstallRunning = false
    }
}

private final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else { return .terminateNow }
        if model.uninstallRunning { return .terminateCancel }
        guard model.confirmDiscardSettings() else { return .terminateCancel }
        guard (model.setupAwaitingSignIn || model.profileAwaitingSignIn), !model.fixtureMode else { return .terminateNow }
        guard !model.busy, !model.contactsLoading else {
            model.setupCheckMessage = "Please wait for the current action before quitting."
            return .terminateCancel
        }
        Task { @MainActor in
            let stopped = await model.stopSetupDiscovery()
            if !stopped {
                let alert = NSAlert()
                alert.messageText = "Couldn't stop finding people"
                alert.informativeText = "The app will stay open so you can retry. Finding people is also set to expire automatically."
                alert.runModal()
            }
            sender.reply(toApplicationShouldTerminate: stopped)
        }
        return .terminateLater
    }
    func applicationDidUpdate(_ notification: Notification) {
        guard let menu = NSApp.mainMenu else { return }
        let hiddenActions: Set<Selector> = [
            #selector(NSWindow.performClose(_:)),
            #selector(NSWindow.toggleTabBar(_:)),
            #selector(NSWindow.toggleTabOverview(_:))
        ]
        for item in menu.items {
            guard let submenu = item.submenu else { continue }
            for entry in submenu.items where entry.action.map(hiddenActions.contains) == true {
                submenu.removeItem(entry)
            }
        }
    }
}

@main
struct SnapchatNotifyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()
    @StateObject private var updater = AppUpdater()
    var body: some Scene {
        WindowGroup("Snapchat Notify", id: "main") {
            MainView().environmentObject(model).environmentObject(updater)
                .frame(minWidth: 760, minHeight: 540)
                .preferredColorScheme(model.fixtureAppearance)
                .onAppear { appDelegate.model = model }
                .task { await model.refresh() }
        }
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .help) { HelpMenuButton() }
            CommandGroup(replacing: .appInfo) {
                Button("About Snapchat Notify") {
                    NSApplication.shared.orderFrontStandardAboutPanel(options: [
                        .credits: NSAttributedString(string: "Ad-hoc signed; not notarized.")
                    ])
                    NSApplication.shared.activate(ignoringOtherApps: true)
                }
                CheckForUpdatesButton(updater: updater)
            }
            CommandMenu("Navigate") {
                Button("Refresh") { Task { await model.refresh() } }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(model.guidedSetupActive || model.interfaceLocked)
                Button("Simple mode") { model.modeRequest = .simple }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                    .disabled(model.guidedSetupActive || model.interfaceLocked)
                Button("Advanced mode") { model.modeRequest = .advanced }
                    .keyboardShortcut("a", modifiers: [.command, .shift])
                    .disabled(model.guidedSetupActive || model.interfaceLocked)
                Divider()
                Button("Overview") { model.navigationRequest = .dashboard }.keyboardShortcut("1", modifiers: .command).disabled(model.guidedSetupActive || model.interfaceLocked)
                Button("People") { model.navigationRequest = .contacts }.keyboardShortcut("2", modifiers: .command).disabled(model.guidedSetupActive || model.interfaceLocked)
                Button("Settings") { model.navigationRequest = .settings }.keyboardShortcut("3", modifiers: .command).disabled(model.guidedSetupActive || model.interfaceLocked)
                Button("Activity") { model.navigationRequest = .history }.keyboardShortcut("4", modifiers: .command).disabled(model.guidedSetupActive || model.interfaceLocked)
                Button("Diagnostics") { model.navigationRequest = .diagnostics }.keyboardShortcut("5", modifiers: .command).disabled(model.guidedSetupActive || model.interfaceLocked)
                Button("Remote Devices") { model.navigationRequest = .remote }.keyboardShortcut("6", modifiers: .command).disabled(model.guidedSetupActive || model.interfaceLocked)
            }
        }
        Window("Snapchat Notify Help", id: "help") { HelpView() }
        MenuBarExtra {
            MenuContent().environmentObject(model)
        } label: {
            Image(systemName: model.overviewNeedsAttention ? "exclamationmark.triangle" :
                    model.status?.overall.level == .healthy ? "bell.badge" : "bell.badge.slash")
        }
    }
}

struct HelpMenuButton: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("Snapchat Notify Help") {
            openWindow(id: "help")
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
        .keyboardShortcut("?", modifiers: .command)
    }
}

struct MenuContent: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openWindow) private var openWindow
    @AppStorage(InterfaceNavigation.preferenceKey) private var modeValue = InterfaceMode.simple.rawValue
    var body: some View {
        let mode = InterfaceNavigation.mode(stored: modeValue)
        let summary = OverviewPresentation(status: model.status, hasRefreshed: model.refreshedAt != nil,
                                           history: model.history, historyUnavailable: model.historyError != nil,
                                           settings: model.loadedSettings, requiresAttention: model.overviewNeedsAttention)
        Text(model.fixtureMode ? "FIXTURE — simulated" :
             (mode == .simple ? summary.headline : "Monitor: \(model.status?.overall.level.rawValue ?? "Unknown")"))
        Button("Open Snapchat Notify") {
            openWindow(id: "main")
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
        Button("Open Settings") { open(.settings) }.disabled(model.guidedSetupActive || model.interfaceLocked)
        Button("Open Activity in Advanced") { open(.history) }.disabled(model.guidedSetupActive || model.interfaceLocked)
        Text(mode == .simple ? "Delivery can’t be confirmed" : "Delivery unverified")
        Divider()
        if !model.guidedSetupActive && !model.interfaceLocked { MenuMonitoringControls() }
        if let message = model.operationMessage {
            Text(mode == .simple ? (model.operationNeedsAttention ? "The last action needs attention." : "Check current status for the last request.") : message)
        }
        Divider()
        Text("Quitting the app does not stop monitoring.")
        Button("Quit app") { NSApplication.shared.terminate(nil) }
    }

    private func open(_ section: AppSection) {
        model.navigationRequest = section
        if let window = NSApplication.shared.windows.first(where: { $0.title == "Snapchat Notify" }) {
            window.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: "main")
        }
        NSApplication.shared.activate(ignoringOtherApps: true)
    }
}

private struct SetupView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.colorScheme) private var scheme
    @State private var showSetup = false

    var body: some View {
        let content = SetupPresentation(assessment: model.installationAssessment)
        let palette = VioletPalette.forScheme(scheme)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Image(systemName: "folder.badge.questionmark")
                    .font(.system(size: 32))
                    .foregroundStyle(Color(violetRGB: palette.accent))
                    .accessibilityHidden(true)
                Text(content.title).font(.title2.bold())
                Text(content.message)
                ForEach(content.steps, id: \.self) { step in
                    Label(step, systemImage: "circle.fill")
                        .labelStyle(.titleAndIcon)
                }
                if !model.migrationBlocked {
                    if model.installationAssessment == .fresh {
                        Button("Review first-time setup…") { showSetup = true }
                            .disabled(model.fixtureMode || model.busy)
                    }
                    Button("Choose an existing setup…") { model.chooseCheckout() }
                        .disabled(model.fixtureMode || model.busy)
                }
            }
            .foregroundStyle(Color(violetRGB: palette.text))
            .frame(maxWidth: 520, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(32)
        }
        .background(Color(violetRGB: palette.canvas))
        .sheet(isPresented: $showSetup) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Review first-time setup").font(.title2.bold())
                Text("Create a private installation and a new empty Chrome profile in Application Support. Install and start the two owned user LaunchAgents; the app does not supervise them.")
                Text("You must install Google Chrome and sign in to Snapchat yourself. No credentials are collected or copied. Monitoring needs a logged-in Mac and can miss activity.")
                Text("Chrome may create cache under Library/Caches. LaunchAgents, app preferences and temporary files are stored in their usual macOS locations.")
                HStack {
                    Button("Cancel") { showSetup = false }
                    Button("Set up") { showSetup = false; Task { await model.runFreshSetup("setup") } }
                        .disabled(model.busy || model.fixtureMode)
                }
            }.padding(24).frame(width: 600)
        }
    }
}

private struct NoticeRegionLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews[0].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: proposal.width ?? size.width, height: min(size.height, 180))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil))
        subviews[1].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

struct MainView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @AppStorage(InterfaceNavigation.preferenceKey) private var modeValue = InterfaceMode.simple.rawValue
    @AppStorage(InterfaceNavigation.explanationKey) private var explanationSeen = false
    @State private var showExplanation = false
    @State private var selection = AppSection.dashboard
    @State private var dismissedNotices = NoticeDismissals()
    private var mode: InterfaceMode { InterfaceNavigation.mode(stored: modeValue) }
    private var palette: VioletPalette { .forScheme(scheme) }

    private func showAdvanced(_ destination: AttentionDestination) {
        let (nextMode, section) = InterfaceNavigation.attention(destination)
        modeValue = nextMode.rawValue
        selection = section
    }

    private var activeNotices: [String: String] {
        var result: [String: String] = [:]
        if model.fixtureMode { result["fixture"] = "fixture" }
        if model.discoveryActive {
            result["discovery"] = "active:\(model.discoveryStatus?.expires ?? 0)"
        } else if model.discoveryUnavailable { result["discovery"] = "unavailable" }
        if let message = model.migrationMessage {
            result["migration"] = "\(message)|\(model.migrationBlocked)|\(model.migrationDiagnostic ?? "")|\(model.runtimeDiagnostic ?? "")"
        }
        if let status = model.status, status.overall.level != .healthy {
            result["Monitoring needs attention. Activity may be missed."] =
                "\(status.overall.level.rawValue)|\(status.overall.detail)|\(status.gapReason)"
        } else if model.checkout != nil && model.status == nil && model.refreshedAt != nil {
            result["Monitoring status is unavailable."] = "unavailable"
        }
        if let message = model.installationMessage, !model.fixtureMode {
            result["The monitoring setup needs attention."] = message
        }
        if model.operationNeedsAttention, let message = model.operationMessage {
            result["The last action could not be completed."] = message
        }
        if model.settingsDiagnostic != nil || model.settingsLocalError {
            result["Settings need attention before they can be applied."] = model.settingsDiagnostic ?? "local error"
        }
        if let error = model.historyError { result["Activity history is unavailable."] = error }
        if let alert = model.history?.health.first(where: { $0.label.hasPrefix("Gap alert") }),
           ["Gap alert failed", "Gap alert timed out"].contains(alert.label) {
            result["A monitoring alert did not complete."] = alert.label
        }
        if let shortcut = model.history?.lastShortcutResult,
           ["Shortcut: Failed", "Shortcut: Timed out", "Shortcut: State error"].contains(shortcut.label) {
            result["The last Shortcut needs attention."] = shortcut.label
        }
        if let error = model.contactsError { result["Contacts need attention."] = error }
        if let recovery = model.browserRecovery { result["browser-recovery"] = recovery.signature }
        if let update = model.autoRuntime { result["auto-runtime"] = update.signature }
        return result
    }

    private func isVisible(_ key: String) -> Bool {
        guard let signature = activeNotices[key] else { return false }
        return !dismissedNotices.isDismissed(key, signature: signature)
    }

    private func dismiss(_ key: String) {
        guard let signature = activeNotices[key] else { return }
        dismissedNotices.dismiss(key, signature: signature)
    }

    @ViewBuilder private func attention(_ message: String, destination: AttentionDestination, key: String? = nil) -> some View {
        let noticeKey = key ?? message
        if isVisible(noticeKey) {
            StatusNotice(message: message, onDismiss: { dismiss(noticeKey) }) {
                Button("Review in Advanced") { showAdvanced(destination) }
            }
        }
    }

    private var notices: some View {
        VStack(spacing: 6) {
            if model.fixtureMode && isVisible("fixture") {
                StatusNotice(message: "FIXTURE MODE — simulated probes; not live monitoring",
                             onDismiss: { dismiss("fixture") }) { EmptyView() }
            }
            if model.discoveryActive {
                if isVisible("discovery") {
                    StatusNotice(message: "Finding people until \(dateText(model.discoveryStatus?.expires.map { Date(timeIntervalSince1970: $0 / 1000) })). Names may be saved on this Mac.",
                                 onDismiss: { dismiss("discovery") }) {
                        Button("Manage") { selection = .contacts }
                            .buttonStyle(VioletButtonStyle())
                    }
                }
            } else if model.discoveryUnavailable {
                attention("Finding people may still be on. Check People to review it.", destination: .contacts, key: "discovery")
            }
            if let message = model.migrationMessage, isVisible("migration") {
                StatusNotice(message: mode == .simple ?
                    (model.migrationBlocked ? "A previous update or move needs recovery before controls can be used." :
                        (model.setupAwaitingSignIn || model.profileAwaitingSignIn ?
                         "Sign in to Snapchat to finish setup. Monitoring may miss activity." :
                        (model.migrationDiagnostic != nil || model.runtimeDiagnostic != nil ?
                         "An update or move needs attention. Review the details in Advanced." :
                         "The last update or move finished. Review its details in Advanced."))) : message,
                             onDismiss: { dismiss("migration") }) {
                    if model.migrationBlocked && model.recoveryActionAvailable {
                        if model.runtimeRecovery {
                            Button("Recover runtime update") { Task { await model.runRuntimeUpdate(recover: true) } }
                                .disabled(model.busy || model.contactsLoading || model.fixtureMode)
                        } else if model.profileRecovery {
                            Button("Recover profile switch") { Task { await model.runProfileSwitch("recover") } }
                                .disabled(model.busy || model.contactsLoading || model.fixtureMode)
                        } else if model.setupRecovery {
                            Button("Resume setup") { Task { await model.runFreshSetup("resume") } }
                                .disabled(model.busy || model.contactsLoading || model.fixtureMode)
                        } else {
                            Button("Recover migration") { Task { await model.runMigration(recover: true) } }
                                .disabled(model.busy || model.contactsLoading || model.fixtureMode)
                        }
                        if model.setupAwaitingSignIn || model.profileAwaitingSignIn {
                            Button("Open Snapchat Web") { Task { await model.runControl("open") } }
                                .disabled(model.busy || model.contactsLoading || model.fixtureMode || model.migrationBlocked)
                            Button("Check sign-in") { showAdvanced(.recovery) }
                        }
                    }
                    if model.migrationBlocked || model.migrationDiagnostic != nil || model.runtimeDiagnostic != nil {
                        Button("Review in Advanced") { showAdvanced(.recovery) }
                    }
                }
            }
            if mode == .simple {
                if let status = model.status, status.overall.level != .healthy {
                    attention("Monitoring needs attention. Activity may be missed.", destination: .monitoring)
                } else if model.checkout != nil && model.status == nil && model.refreshedAt != nil {
                    attention("Monitoring status is unavailable.", destination: .monitoring)
                }
                if model.installationMessage != nil && !model.fixtureMode {
                    attention("The monitoring setup needs attention.", destination: .monitoring)
                }
                if model.operationNeedsAttention, model.operationMessage != nil {
                    attention("The last action could not be completed.", destination: model.settingsDiagnostic == nil ? .monitoring : .settings)
                }
                if model.settingsDiagnostic != nil || model.settingsLocalError {
                    attention("Settings need attention before they can be applied.", destination: .settings)
                }
                if model.historyError != nil {
                    attention("Activity history is unavailable.", destination: .monitoring)
                }
                if let alert = model.history?.health.first(where: { $0.label.hasPrefix("Gap alert") }),
                   ["Gap alert failed", "Gap alert timed out"].contains(alert.label) {
                    attention("A monitoring alert did not complete.", destination: .history)
                }
                if let shortcut = model.history?.lastShortcutResult,
                   ["Shortcut: Failed", "Shortcut: Timed out", "Shortcut: State error"].contains(shortcut.label) {
                    attention("The last Shortcut needs attention.", destination: .history)
                }
                if model.contactsError != nil {
                    attention("Contacts need attention.", destination: .contacts)
                }
            }
            if let recovery = model.browserRecovery, isVisible("browser-recovery") {
                StatusNotice(message: recovery.message, onDismiss: { dismiss("browser-recovery") }) {
                    if recovery.kind == .failed {
                        Button("Review in Advanced") { showAdvanced(.recovery) }
                    }
                }
            }
            if let update = model.autoRuntime, isVisible("auto-runtime") {
                StatusNotice(message: update.message, onDismiss: { dismiss("auto-runtime") }) {
                    if update.kind == .failed {
                        Button("Review in Advanced") { showAdvanced(.recovery) }
                    }
                }
            }
            if dismissedNotices.hasDismissed {
                Button("Show dismissed notices") { dismissedNotices.showAll() }
                    .buttonStyle(VioletButtonStyle())
            }
        }
        .padding(.horizontal, 12)
    }

    var body: some View {
        Group {
          if let finalizing = model.finalizing {
            FinalizingView(state: finalizing)
          } else if model.uninstallComplete {
            RemovalCompleteView()
          } else if model.installationAssessment == .recovery(.uninstall) {
            RemovalRecoveryView()
          } else if model.guidedSetupActive {
            GuidedSetupView()
          } else {
          VStack(spacing: 0) {
          NoticeRegionLayout {
              notices.fixedSize(horizontal: false, vertical: true).hidden().accessibilityHidden(true)
              ScrollView { notices }
          }
            .background(Color(violetRGB: palette.canvas))
            NavigationSplitView {
                    VStack(alignment: .leading, spacing: 16) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Snapchat Notify").font(.system(size: 14, weight: .bold))
                                .foregroundStyle(Color(violetRGB: palette.text))
                            Text("YOUR MONITOR").font(.system(size: 11, weight: .bold))
                                .tracking(1).foregroundStyle(Color(violetRGB: palette.secondary))
                        }.padding(.horizontal, 16).padding(.top, 18)
                        List(InterfaceNavigation.sections(for: mode), selection: $selection) { item in
                            HStack(spacing: 10) {
                                Image(systemName: item.symbol)
                                    .frame(width: 20)
                                    .foregroundStyle(Color(violetRGB: item == selection ? palette.accent : palette.text))
                                    .accessibilityHidden(true)
                                Text(item.title)
                            }
                                .accessibilityElement(children: .combine)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Color(violetRGB: item == selection ? palette.accent : palette.text))
                                .padding(.vertical, 5)
                                .tag(item)
                                .listRowBackground(
                                    RoundedRectangle(cornerRadius: 12)
                                        .fill(Color(violetRGB: item == selection ? palette.selection : palette.canvas))
                                )
                        }
                        .listStyle(.sidebar)
                        .scrollContentBackground(.hidden)
                        .accessibilityLabel("Sections")
                        VStack(alignment: .leading, spacing: 8) {
                            Text("VIEW MODE").font(.system(size: 11, weight: .bold))
                                .tracking(1).foregroundStyle(Color(violetRGB: palette.secondary))
                            VioletModeSelector(selection: Binding(
                                get: { mode },
                                set: { next in
                                    selection = InterfaceNavigation.landing(selection, in: next)
                                    modeValue = next.rawValue
                                }))
                        }.padding(.horizontal, 12).padding(.bottom, 16)
                    }
                    .background(Color(violetRGB: palette.canvas))
                    .navigationSplitViewColumnWidth(min: 170, ideal: 190)
                } detail: {
                    if model.checkout == nil && selection != .diagnostics {
                        SetupView()
                    } else {
                        GeometryReader { geometry in
                            ZStack {
                                if selection != .settings {
                                    Group {
                                        switch selection {
                                        case .history: HistoryView()
                                        case .diagnostics: DiagnosticsView()
                                        case .remote: RemoteDevicesView()
                                        case .contacts: ContactsView(mode: mode, chooseTarget: { selection = .settings })
                                        default: DashboardView(mode: mode)
                                        }
                                    }
                                    .frame(width: max(0, geometry.size.width - 48),
                                           height: max(0, geometry.size.height - 48), alignment: .topLeading)
                                }
                                SettingsView(mode: mode)
                                    .frame(width: max(0, geometry.size.width - 48),
                                           height: max(0, geometry.size.height - 48), alignment: .topLeading)
                                    .opacity(selection == .settings ? 1 : 0)
                                    .allowsHitTesting(selection == .settings)
                                    .accessibilityHidden(selection != .settings)
                            }
                            .frame(width: max(0, geometry.size.width - 48),
                                   height: max(0, geometry.size.height - 48), alignment: .topLeading)
                            .padding(24)
                        }
                        .background(Color(violetRGB: palette.canvas))
                    }
                }
          }
          }
        }
        .toolbarBackground(Color(violetRGB: palette.canvas), for: .windowToolbar)
        .toolbarBackground(.visible, for: .windowToolbar)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                HStack(spacing: 6) {
                    if model.busy || model.contactsLoading {
                        ProgressView().controlSize(.small)
                    } else {
                        Circle().fill(Color(violetRGB: model.windowStatus == "Needs attention" ? palette.attention : palette.accent))
                            .frame(width: 8, height: 8)
                    }
                    Text(model.windowStatus).font(.caption.weight(.semibold))
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Status: \(model.windowStatus)")
            }
        }
        .onAppear {
            if !explanationSeen && !model.guidedSetupActive && !model.interfaceLocked { showExplanation = true }
            if model.fixtureMode,
               let name = ProcessInfo.processInfo.environment["SNAP_NOTIFY_FIXTURE_SECTION"],
               let section = AppSection(rawValue: name) {
                selection = InterfaceNavigation.landing(section, in: mode)
            }
            applyNavigationRequest()
        }
        .onChange(of: modeValue) {
            selection = InterfaceNavigation.landing(selection, in: mode)
        }
        .onChange(of: model.navigationRequest) {
            applyNavigationRequest()
        }
        .onChange(of: model.modeRequest) {
            guard let requested = model.modeRequest else { return }
            selection = InterfaceNavigation.landing(selection, in: requested)
            modeValue = requested.rawValue
            model.modeRequest = nil
        }
        .onChange(of: model.guidedSetupActive) {
            if !model.guidedSetupActive && !explanationSeen && !model.interfaceLocked { showExplanation = true }
        }
        .onChange(of: model.interfaceLocked) {
            if !model.interfaceLocked && !model.guidedSetupActive && !explanationSeen { showExplanation = true }
        }
        .onChange(of: activeNotices) {
            dismissedNotices.reconcile(activeNotices)
        }
        .alert("Simple and Advanced", isPresented: $showExplanation) {
            Button("Got it") { explanationSeen = true }
        } message: {
            Text("Simple keeps everyday controls together. Switch to Advanced in the sidebar for activity, diagnostics and detailed settings. Monitoring does not change.")
        }
    }

    private func applyNavigationRequest() {
        guard let requested = model.navigationRequest else { return }
        let (nextMode, section) = InterfaceNavigation.navigate(to: requested, in: mode)
        modeValue = nextMode.rawValue
        selection = section
        model.navigationRequest = nil
    }
}

func dateText(_ date: Date?) -> String {
    guard let date else { return "Unknown" }
    return date.formatted(date: .abbreviated, time: .standard)
}

func durationText(_ seconds: TimeInterval?) -> String {
    guard let seconds else { return "None reported" }
    return "\(Int(seconds)) seconds"
}

struct SignalRow: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    let signal: Signal
    var body: some View {
        HStack(alignment: .top) {
            Text(title).frame(width: 180, alignment: .leading)
            VStack(alignment: .leading) {
                Text(signal.label).bold()
                Text(signal.detail).foregroundStyle(Color(violetRGB: VioletPalette.forScheme(scheme).secondary))
            }
        }.padding(.vertical, 3)
    }
}

struct HistoryView: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Activity").font(.largeTitle.bold())
            ViewThatFits(in: .horizontal) {
                HStack { filters }
                VStack(alignment: .leading) { filters }
            }
            .onChange(of: model.filter) { Task { await model.refresh() } }
            .onChange(of: model.newestFirst) { Task { await model.refresh() } }
            if let error = model.historyError { Text(error).foregroundStyle(.red) }
            if let history = model.history {
                if history.contactLabelsUnavailable { Text("Local contact labels could not be read.").foregroundStyle(.orange) }
                List {
                    Section("Events (up to 500)") {
                        if history.events.isEmpty { Text("No matching activity recorded.").foregroundStyle(.secondary) }
                        ForEach(history.events) { row in
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(row.type.label) • \(row.isTarget ? (row.contactLabel ?? "Target") : "Other or unconfirmed")").bold()
                                Text("\(dateText(row.observedAt)) • Processed: Unknown").foregroundStyle(.secondary)
                                Text(row.automation.isEmpty ? "Automation: none recorded" : row.automation.joined(separator: " • "))
                            }.padding(.vertical, 3)
                        }
                    }
                    if model.showHealth {
                        Section("Health (latest 100)") {
                            if history.health.isEmpty { Text("No health records yet.").foregroundStyle(.secondary) }
                            ForEach(history.health) { row in
                                Text("\(dateText(row.observedAt)) • \(row.label)\(row.gapDuration.map { " • \(durationText($0))" } ?? "")")
                            }

                        }
                    }
                }
                .scrollContentBackground(.hidden)
            } else if model.historyError == nil {
                ProgressView("Loading history…")
            }
        }
    }

    @ViewBuilder private var filters: some View {
        Picker("Event", selection: $model.filter) {
            Text("All").tag(EventType?.none)
            ForEach(EventType.allCases) { type in Text(type.label).tag(Optional(type)) }
        }.frame(width: 200)
        Picker("Order", selection: $model.newestFirst) {
            Text("Newest first").tag(true)
            Text("Oldest first").tag(false)
        }.frame(width: 200)
        Toggle("Health", isOn: $model.showHealth)
    }
}

struct DiagnosticsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var showMigration = false
    @State private var showRuntimeUpdate = false
    @State private var showProfileSwitch = false
    @State private var discoveryDiagnostic: String?
    @State private var discoveryDiagnosticError: String?
    @State private var discoveryDiagnosticLoading = false
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Diagnostics").font(.largeTitle.bold())
                Text("Checkout: \(model.checkout?.path ?? "Unknown")").textSelection(.enabled)
                Text("History: helper/data/history.sqlite (read-only)")
                Text("Chrome agent: \(agentText(model.status?.agents.chrome))")
                Text("Watcher agent: \(agentText(model.status?.agents.watcher))")
                Text("Monitor state schema: \(model.status?.updatedAt == nil ? "Unknown" : "1")")
                Text("macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
                if let checkout = model.checkout, LaunchctlClient(checkout: checkout).isManaged {
                    Text(runtimeStatus(checkout))
                    Text("Automatic helper update: \(model.autoRuntimeStatus)").textSelection(.enabled)
                }
                Text("Refreshed: \(dateText(model.refreshedAt))")
                ForEach(model.status?.diagnostics ?? [], id: \.self) { Text($0).foregroundStyle(.orange) }
                if let error = model.historyError { Text(error).foregroundStyle(.red) }
                if model.migrationBlocked && model.recoveryActionAvailable {
                    if model.runtimeRecovery {
                        Button("Recover runtime update") { Task { await model.runRuntimeUpdate(recover: true) } }
                            .disabled(model.busy || model.contactsLoading || model.fixtureMode)
                    } else if model.profileRecovery {
                        Button("Recover profile switch") { Task { await model.runProfileSwitch("recover") } }
                            .disabled(model.busy || model.contactsLoading || model.fixtureMode)
                    } else if model.setupRecovery {
                        Button("Resume setup") { Task { await model.runFreshSetup("resume") } }
                            .disabled(model.busy || model.contactsLoading || model.fixtureMode)
                    } else {
                        Button("Recover migration") { Task { await model.runMigration(recover: true) } }
                            .disabled(model.busy || model.contactsLoading || model.fixtureMode)
                    }
                }
                if let diagnostic = model.settingsDiagnostic {
                    Text(diagnostic).textSelection(.enabled)
                    Button("Copy diagnostic details") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(diagnostic, forType: .string)
                    }
                }
                if let diagnostic = model.migrationDiagnostic {
                    Text(diagnostic).textSelection(.enabled)
                    Button("Copy migration diagnostic") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(diagnostic, forType: .string)
                    }
                }
                if let diagnostic = model.runtimeDiagnostic {
                    Text(diagnostic).textSelection(.enabled)
                    Button("Copy runtime update diagnostic") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(diagnostic, forType: .string)
                    }
                }
                Button("Read discovery diagnostic") {
                    guard let checkout = model.checkout else { return }
                    discoveryDiagnosticLoading = true
                    discoveryDiagnosticError = nil
                    Task {
                        let result = await Task.detached(priority: .utility) {
                            Result { try ContactsClient(checkout: checkout).discoveryDiagnostic() }
                        }.value
                        discoveryDiagnosticLoading = false
                        switch result {
                        case .success(let value): discoveryDiagnostic = value
                        case .failure: discoveryDiagnostic = nil; discoveryDiagnosticError = "Discovery diagnostic unavailable."
                        }
                    }
                }.disabled(model.checkout == nil || model.fixtureMode || model.busy || model.migrationBlocked || discoveryDiagnosticLoading)
                if let error = discoveryDiagnosticError { Text(error).foregroundStyle(.orange) }
                if let diagnostic = discoveryDiagnostic {
                    Text(diagnostic).textSelection(.enabled)
                    Button("Copy discovery diagnostic") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(diagnostic, forType: .string)
                    }
                }
                if model.fixtureMode {
                    Button("Preview migration…") { showMigration = true }
                } else {
                    Button("Choose another checkout…") { model.chooseCheckout() }.disabled(model.busy || model.migrationBlocked)
                    if let checkout = model.checkout, !LaunchctlClient(checkout: checkout).isManaged {
                        Button("Move to managed runtime…") { showMigration = true }.disabled(model.busy || model.contactsLoading || model.migrationBlocked)
                    } else if model.checkout != nil {
                        if !model.usesManagedProfile && !model.profileAwaitingSignIn && !model.setupAwaitingSignIn {
                            Button("Review new Chrome profile…") { showProfileSwitch = true }
                                .disabled(model.busy || model.contactsLoading || model.migrationBlocked)
                        }
                        Button("Clear browser cache…") { Task { await model.clearBrowserCache() } }
                            .disabled(model.busy || model.contactsLoading || model.migrationBlocked ||
                                      model.profileAwaitingSignIn || model.setupAwaitingSignIn || !model.usesManagedProfile)
                        Button("Preview runtime update…") {
                            Task { if await model.prepareRuntimeUpdate() { showRuntimeUpdate = true } }
                        }.disabled(model.busy || model.contactsLoading || model.migrationBlocked ||
                                   model.profileAwaitingSignIn || model.setupAwaitingSignIn)
                    }
                }
                Text("Actions only control the existing LaunchAgents.").foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .sheet(isPresented: $showMigration) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Review migration").font(.title2.bold())
                Text("Monitoring stops briefly; activity during the switch may be missed. Agents require a logged-in GUI session.")
                Text("Copy config and a SQLite-consistent history snapshot (including WAL changes) to ~/Library/Application Support/SnapchatNotify. Copy events, monitor state, trigger state, config backup, agent logs and raw captures if present. Unknown data files stop migration rather than being omitted.")
                Text("Copy the bundled Node and backend to the managed runtime. Back up the current config and plists. Replace both owned LaunchAgent plists under their existing labels and restart them using the managed runtime. New locks and ownership records are created; old locks are not copied.")
                Text("The original checkout and its data stay in place. If recovery is needed, managed files and backups are retained. The app will not supervise either process.")
                HStack {
                    Button("Cancel") { showMigration = false }
                    Button("Migrate") {
                        showMigration = false
                        Task { await model.runMigration(recover: false) }
                    }.disabled(model.busy || model.contactsLoading || model.migrationBlocked || model.fixtureMode)
                }
                if model.fixtureMode { Text("Fixture mode: migration is disabled.").foregroundStyle(.secondary) }
            }.padding(24).frame(width: 600)
        }
        .sheet(isPresented: $showRuntimeUpdate) {
            if let preview = model.runtimePreview {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Review runtime update").font(.title2.bold())
                    Text("Monitoring stops during the update. Activity may be missed, and agents require a logged-in GUI session.")
                    Text("Node: \(preview.oldNode) → \(preview.newNode)")
                    Text("Backend: \(preview.oldBundle.prefix(12)) → \(preview.newBundle.prefix(12))")
                    Text("History schema: \(preview.originalSchema) → \(preview.targetSchema)")
                    Text("Contacts schema: \(preview.originalContactsSchema.map(String.init) ?? "not created") → \(preview.targetContactsSchema.map(String.init) ?? "not supported")")
                    Text("Runtime files changed: \(preview.changedFiles.isEmpty ? "none" : preview.changedFiles.joined(separator: ", "))")
                    Text("The previous runtime and agent files and a private, SQLite-consistent history backup are retained. The existing two agents are restarted and checked; failures trigger recovery.")
                    HStack {
                        Button("Cancel") { showRuntimeUpdate = false }
                        Button("Update") {
                            showRuntimeUpdate = false
                            Task { await model.runRuntimeUpdate(recover: false) }
                        }.disabled(model.busy || model.contactsLoading || model.migrationBlocked)
                    }
                }.padding(24).frame(width: 600)
            }
        }
        .sheet(isPresented: $showProfileSwitch) {
            VStack(alignment: .leading, spacing: 12) {
                Text(model.profileAwaitingSignIn ? "Restore previous profile" : "Review new Chrome profile").font(.title2.bold())
                Text("Monitoring stops during the switch and activity may be missed. The old ~/SnapChrome profile is never moved, copied, or deleted.")
                Text(model.profileAwaitingSignIn
                     ? "The current new profile and its data remain in place. The previous owned agents will be restored."
                     : "A new empty profile is created under Application Support. You must manually sign in to Snapchat again; no cookies or credentials are copied. Chrome may store cache under Library/Caches.")
                HStack {
                    Button("Cancel") { showProfileSwitch = false }
                    Button(model.profileAwaitingSignIn ? "Restore previous profile" : "Switch profile") {
                        let action = model.profileAwaitingSignIn ? "recover" : "switch"
                        showProfileSwitch = false
                        Task { await model.runProfileSwitch(action) }
                    }.disabled(model.busy || model.contactsLoading || model.migrationBlocked)
                }
            }.padding(24).frame(width: 600)
        }
    }
    private func runtimeStatus(_ checkout: URL) -> String {
        guard let bundle = Bundle.main.resourceURL?.appendingPathComponent("runtime/manifest.json"),
              let installed = try? JSONDecoder().decode(RuntimeManifest.self, from: Data(contentsOf: checkout.appendingPathComponent("runtime/manifest.json"))),
              let bundled = try? JSONDecoder().decode(RuntimeManifest.self, from: Data(contentsOf: bundle)) else {
            return "Managed runtime version: unknown"
        }
        if installed.nodeVersion.compare(bundled.nodeVersion, options: .numeric) == .orderedAscending {
            return "Installed Node runtime is older than the bundled version."
        }
        return installed.bundle == bundled.bundle ? "Installed runtime matches the bundled version." :
            "Installed runtime differs from the bundled version."
    }
    private func agentText(_ state: Availability?) -> String {
        switch state {
        case .available: return "Loaded (policy unverified)"
        case .unavailable: return "Not loaded"
        default: return "Unknown"
        }
    }
}
