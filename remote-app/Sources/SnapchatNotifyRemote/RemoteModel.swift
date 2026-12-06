import Combine
import Foundation
import RemoteCore

enum SetupStep: Int, CaseIterable {
    case welcome, tailscale, connect, commands, finished
}

enum Tab: String, CaseIterable, Identifiable {
    case status = "Status", commands = "Commands", activity = "Activity", settings = "Settings"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .status: return "antenna.radiowaves.left.and.right"
        case .commands: return "bolt.fill"
        case .activity: return "clock"
        case .settings: return "gearshape"
        }
    }
}

struct Notice: Equatable {
    let text: String
    let isError: Bool
}

@MainActor
final class RemoteModel: ObservableObject {
    @Published var pairing: LocalPairing?
    @Published var status: CoreStatus?
    @Published var commands: [RemoteCommand] = []
    @Published var listener: ListenerState?
    @Published var activity: [ActivityEntry] = []
    @Published var agentRunning = false
    @Published var agentInstallation: ListenerAgent.Installation = .missing
    @Published var shortcuts: [String] = []
    @Published var notice: Notice?
    @Published var busy: String?
    @Published var setupStep: SetupStep = .welcome
    @Published var inSetup = false
    @Published var tailscaleAddress: String?
    @Published var tailscaleInstalled = false
    @Published var tab: Tab = .status
    @Published var waitingForApproval = false

    let paths = RemotePaths()
    private let core: CoreClient
    private let agent: ListenerAgent
    private var pairTask: Task<Void, Never>?
    private var timer: Timer?
    private var ticks = 0

    var appVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "this version" }
    var otherPlatforms: String { otherPlatformsNotice(version: appVersion) }

    var coreBinary: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/snapchat-notify-remote") }

    init() {
        let binary = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/snapchat-notify-remote")
        core = CoreClient(binary: binary, directory: RemotePaths().support)
        agent = ListenerAgent(binary: binary)
    }

    var isPaired: Bool { pairing != nil }
    var showsSetup: Bool { !isPaired || inSetup }

    var connection: (text: String, tone: ConnectionPresentation.Tone) {
        ConnectionPresentation.describe(listener, agentRunning: agentRunning, paired: isPaired)
    }

    func start() {
        guard timer == nil else { return }
        try? agent.repairIfStale()
        refreshLocal()
        Task { await refreshShortcuts() }
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        ticks += 1
        refreshLocal()
        if ticks % 10 == 0 { Task { await refreshStatus() } }
    }

    /// Cheap checks of local files only; nothing here touches the network.
    func refreshLocal() {
        pairing = LocalPairing.read(paths.support.appendingPathComponent("config.json"))
        if let data = try? Data(contentsOf: paths.stateFile), data.count < 65_536 { listener = ListenerState.parse(data) } else { listener = nil }
        if let data = try? Data(contentsOf: paths.activityFile) { activity = ActivityEntry.parse(data) } else { activity = [] }
        agentInstallation = agent.installation()
        agentRunning = agent.isRunning()
        tailscaleAddress = Tailscale.localAddress()
        tailscaleInstalled = Tailscale.appInstalled()
        if isPaired { Task { await refreshCommands() } }
    }

    func refreshCommands() async {
        if let list = try? await core.commands() { commands = list }
    }

    func refreshStatus() async {
        guard isPaired else { status = nil; return }
        do { status = try await core.status() } catch { status = nil }
    }

    func refreshShortcuts() async { shortcuts = await ShortcutCatalog.load() }

    private func fail(_ error: Error) {
        notice = Notice(text: (error as? LocalizedError)?.errorDescription ?? "Something went wrong.", isError: true)
    }

    func check(address: String) async -> String? {
        busy = "Checking the server…"
        defer { busy = nil }
        do { return try await core.discover(address: address) } catch { fail(error); return nil }
    }

    func pair(address: String, code: String, fingerprint: String, nickname: String, discovered: String?) {
        guard pairTask == nil else { return }
        if let typed = Input.fingerprint(fingerprint), let discovered {
            let seen = discovered.filter { !$0.isWhitespace }
            if !seen.hasPrefix(typed) {
                notice = Notice(text: "That fingerprint doesn't match what this server presented. Check the server's Remote Devices screen and type it again.", isError: true)
                return
            }
        }
        notice = nil
        waitingForApproval = true
        busy = "Waiting for the server's owner to approve this device…"
        pairTask = Task { [core] in
            do {
                try await core.pair(address: address, code: code, fingerprint: fingerprint, nickname: nickname)
                self.waitingForApproval = false
                self.busy = nil
                self.pairTask = nil
                self.refreshLocal()
                self.setupStep = .commands
                self.inSetup = true
                await self.refreshStatus()
            } catch {
                self.waitingForApproval = false
                self.busy = nil
                self.pairTask = nil
                if !Task.isCancelled { self.fail(error) }
            }
        }
    }

    func cancelPairing() {
        pairTask?.cancel()
        notice = nil
    }

    func add(_ draft: CommandDraft) async -> Bool {
        busy = "Saving…"
        defer { busy = nil }
        do {
            try await core.add(draft)
            await refreshCommands()
            return true
        } catch { fail(error); return false }
    }

    func setEnabled(_ command: RemoteCommand, _ enabled: Bool) async {
        do { try await core.setEnabled(command.id, enabled: enabled); await refreshCommands() } catch { fail(error) }
    }

    func remove(_ command: RemoteCommand) async {
        do { try await core.remove(command.id); await refreshCommands() } catch { fail(error) }
    }

    func test(_ command: RemoteCommand) async {
        busy = "Running “\(command.label)”…"
        defer { busy = nil }
        do {
            try await core.test(command.id)
            notice = Notice(text: "“\(command.label)” ran.", isError: false)
        } catch { fail(error) }
        refreshLocal()
    }

    func setListening(_ on: Bool) {
        do {
            if on { try agent.install() } else { try agent.uninstall() }
            notice = nil
        } catch { fail(error) }
        refreshLocal()
    }

    /// Stops listening, then removes this device's key, server and commands.
    func forget() async {
        busy = "Forgetting this server…"
        defer { busy = nil }
        do {
            try agent.uninstall()
            try await core.forget()
            status = nil
            commands = []
            inSetup = false
            setupStep = .welcome
            notice = Notice(text: "This device was forgotten. To remove it from the server too, use Forget on the server's Remote Devices screen.", isError: false)
        } catch { fail(error) }
        refreshLocal()
    }
}
