import SwiftUI
import AppKit
import SnapCore

@MainActor
final class AppModel: ObservableObject {
    @Published var checkout: URL?
    @Published var status: Status?
    @Published var history: HistorySnapshot?
    @Published var historyError: String?
    @Published var filter: EventType?
    @Published var newestFirst = true
    @Published var showHealth = true
    @Published var refreshedAt: Date?
    let fixtureMode: Bool
    private let fixtureState: String
    private var refreshing = false
    private var timer: Timer?

    init() {
        let args = CommandLine.arguments
        let argumentPath = args.firstIndex(of: "--fixture").flatMap { index in
            args.indices.contains(index + 1) ? args[index + 1] : nil
        }
        if let fixturePath = argumentPath ?? ProcessInfo.processInfo.environment["SNAP_NOTIFY_FIXTURE_CHECKOUT"] {
            fixtureMode = true
            checkout = URL(fileURLWithPath: fixturePath, isDirectory: true)
            if let stateIndex = args.firstIndex(of: "--fixture-state"), args.indices.contains(stateIndex + 1) {
                fixtureState = args[stateIndex + 1]
            } else { fixtureState = ProcessInfo.processInfo.environment["SNAP_NOTIFY_FIXTURE_STATE"] ?? "healthy" }
        } else {
            fixtureMode = false
            fixtureState = ""
            if let saved = UserDefaults.standard.string(forKey: "checkoutPath"), Self.isCheckout(URL(fileURLWithPath: saved)) {
                checkout = URL(fileURLWithPath: saved, isDirectory: true)
            } else {
                let home = FileManager.default.homeDirectoryForCurrentUser
                let candidates = ["GitHub/snapchat-notify", "Documents/GitHub/snapchat-notify", "snapchat-notify"]
                checkout = candidates.map { home.appendingPathComponent($0, isDirectory: true) }.first(where: Self.isCheckout)
                if let checkout { UserDefaults.standard.set(checkout.path, forKey: "checkoutPath") }
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
    }

    static func isCheckout(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.appendingPathComponent("helper/cli.js").path)
    }

    func chooseCheckout() {
        guard !fixtureMode else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = "Select the existing snapchat-notify checkout. Its files remain in place."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard Self.isCheckout(url) else {
            let alert = NSAlert()
            alert.messageText = "Not a Snapchat Notify checkout"
            alert.informativeText = "Select the folder containing helper/cli.js."
            alert.runModal()
            return
        }
        checkout = url
        UserDefaults.standard.set(url.path, forKey: "checkoutPath")
        status = nil
        history = nil
        Task { await refresh() }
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
            do {
                history = .success(try HistoryReader().read(database: checkout.appendingPathComponent("helper/data/history.sqlite"),
                                                           filter: filter, newestFirst: newestFirst))
            } catch { history = .failure(error) }
            return (state, history)
        }.value
        guard self.checkout == checkout else { return }
        status = result.0
        switch result.1 {
        case .success(let value): history = value; historyError = nil
        case .failure(let error): history = nil; historyError = error.localizedDescription
        }
        refreshedAt = Date()
    }
}

@main
struct SnapchatNotifyApp: App {
    @StateObject private var model = AppModel()
    var body: some Scene {
        WindowGroup("Snapchat Notify", id: "main") {
            MainView().environmentObject(model)
                .frame(minWidth: 760, minHeight: 540)
                .task { await model.refresh() }
        }
        MenuBarExtra {
            MenuContent().environmentObject(model)
        } label: {
            Image(systemName: model.status?.overall.level == .healthy ? "bell.badge" : "bell.badge.slash")
        }
    }
}

struct MenuContent: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Text(model.fixtureMode ? "FIXTURE — simulated" : "Monitor: \(model.status?.overall.level.rawValue ?? "Unknown")")
        Button("Open Snapchat Notify") {
            openWindow(id: "main")
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
        Text("Delivery unverified")
        Divider()
        Button("Quit app") { NSApplication.shared.terminate(nil) }
    }
}

struct MainView: View {
    @EnvironmentObject private var model: AppModel
    @State private var selection = "Dashboard"
    var body: some View {
        VStack(spacing: 0) {
            if model.fixtureMode {
                Text("FIXTURE MODE — simulated probes; not live monitoring")
                    .frame(maxWidth: .infinity).padding(6).background(.orange.opacity(0.25))
            }
            if model.checkout == nil {
                VStack(spacing: 14) {
                    Image(systemName: "folder.badge.questionmark").font(.system(size: 40))
                    Text("Choose your existing checkout").font(.title2.bold())
                    Text("The app reads the existing monitor files in place. It does not start or stop monitoring.")
                        .multilineTextAlignment(.center).foregroundStyle(.secondary)
                    Button("Choose folder…") { model.chooseCheckout() }
                }.padding(40).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                NavigationSplitView {
                    List(["Dashboard", "History", "Diagnostics"], id: \.self, selection: $selection) { item in
                        Text(item).tag(item)
                    }.navigationSplitViewColumnWidth(min: 150, ideal: 180)
                } detail: {
                    Group {
                        switch selection {
                        case "History": HistoryView()
                        case "Diagnostics": DiagnosticsView()
                        default: DashboardView()
                        }
                    }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
        }
    }
}

private func dateText(_ date: Date?) -> String {
    guard let date else { return "Unknown" }
    return date.formatted(date: .abbreviated, time: .standard)
}

private func durationText(_ seconds: TimeInterval?) -> String {
    guard let seconds else { return "None reported" }
    return "\(Int(seconds)) seconds"
}

struct SignalRow: View {
    let title: String
    let signal: Signal
    var body: some View {
        HStack(alignment: .top) {
            Text(title).frame(width: 180, alignment: .leading)
            VStack(alignment: .leading) {
                Text(signal.level.rawValue).bold()
                Text(signal.detail).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 3)
    }
}

struct DashboardView: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Dashboard").font(.largeTitle.bold())
                Text("The app is open; monitoring runs separately.").foregroundStyle(.secondary)
                if let status = model.status {
                    SignalRow(title: "Overall monitoring", signal: status.overall)
                    SignalRow(title: "Watcher", signal: status.watcher)
                    SignalRow(title: "Chrome connection", signal: status.chrome)
                    SignalRow(title: "Snapchat page", signal: status.page)
                    SignalRow(title: "Automatic recovery", signal: status.recovery)
                    Divider()
                    Text("Signed in: Unknown   •   Event delivery: Unverified")
                    Text("Target configured: \(status.targetConfigured.map { $0 ? "Yes" : "No" } ?? "Unknown")")
                    Text("Active gap: \(status.gapDuration == nil ? "None reported" : "\(durationText(status.gapDuration)) — \(status.gapReason)")")
                    Text("Last healthy: \(dateText(status.lastHealthyAt))")
                    Text("Last gap duration: \(durationText(status.lastGapDuration))")
                    Text("Last event: \(model.history?.lastEvent.map { "\($0.type.label) — \(dateText($0.observedAt))" } ?? "Unknown")")
                    Text("Last successful Shortcut: \(dateText(model.history?.lastShortcut))")
                    Text("Last heartbeat: \(dateText(status.updatedAt))")
                } else { Text("Status unavailable").foregroundStyle(.secondary) }
                if let error = model.historyError { Text(error).foregroundStyle(.red) }
                Text("A healthy monitor cannot prove notification delivery or sign-in.").font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct HistoryView: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("History").font(.largeTitle.bold())
            HStack {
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
            .onChange(of: model.filter) { Task { await model.refresh() } }
            .onChange(of: model.newestFirst) { Task { await model.refresh() } }
            if let error = model.historyError { Text(error).foregroundStyle(.red) }
            if let history = model.history {
                List {
                    Section("Events (up to 500)") {
                        ForEach(history.events) { row in
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(row.type.label) • \(row.isTarget ? "Target" : "Other or unconfirmed")").bold()
                                Text("\(dateText(row.observedAt)) • Processed: Unknown").foregroundStyle(.secondary)
                                Text(row.automation.isEmpty ? "Automation: none recorded" : row.automation.joined(separator: " • "))
                            }.padding(.vertical, 3)
                        }
                    }
                    if model.showHealth {
                        Section("Health (latest 100)") {
                            ForEach(history.health) { row in
                                Text("\(dateText(row.observedAt)) • \(row.label)\(row.gapDuration.map { " • \(durationText($0))" } ?? "")")
                            }
                        }
                    }
                }
            }
        }
    }
}

struct DiagnosticsView: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Diagnostics").font(.largeTitle.bold())
                Text("Checkout: \(model.checkout?.path ?? "Unknown")").textSelection(.enabled)
                Text("History: helper/data/history.sqlite (read-only)")
                Text("Chrome agent: \(agentText(model.status?.agents.chrome))")
                Text("Watcher agent: \(agentText(model.status?.agents.watcher))")
                Text("Monitor state schema: \(model.status?.updatedAt == nil ? "Unknown" : "1")")
                Text("App: Stage 1 • macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
                Text("Refreshed: \(dateText(model.refreshedAt))")
                ForEach(model.status?.diagnostics ?? [], id: \.self) { Text($0).foregroundStyle(.orange) }
                if let error = model.historyError { Text(error).foregroundStyle(.red) }
                if !model.fixtureMode { Button("Choose another checkout…") { model.chooseCheckout() } }
                Text("Settings and agent controls are not available in Stage 1.").foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    private func agentText(_ state: Availability?) -> String {
        switch state {
        case .available: return "Loaded (policy unverified)"
        case .unavailable: return "Not loaded"
        default: return "Unknown"
        }
    }
}
