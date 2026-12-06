import RemoteCore
import SnapCore
import SwiftUI

struct RootView: View {
    @ObservedObject var model: RemoteModel
    @ObservedObject var updater: AppUpdater

    var body: some View {
        Group {
            if model.showsSetup {
                SetupView(model: model)
            } else {
                MainView(model: model, updater: updater)
            }
        }
        .frame(minWidth: 640, minHeight: 560)
        .remoteCanvas()
        .onAppear { model.start() }
    }
}

struct NoticeBar: View {
    @ObservedObject var model: RemoteModel
    var body: some View {
        if let busy = model.busy {
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text(busy) }
                .font(.callout).accessibilityElement(children: .combine)
        } else if let notice = model.notice {
            Label(notice.text, systemImage: notice.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.callout)
                .foregroundStyle(notice.isError ? Color.red : Color.green)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: Setup

struct SetupView: View {
    @ObservedObject var model: RemoteModel
    @State private var address = ""
    @State private var fingerprint = ""
    @State private var code = ""
    @State private var nickname = Host.current().localizedName ?? ""
    @State private var discovered: String?
    @State private var listen = true

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Set up Snapchat Notify Remote").font(.largeTitle.bold())
            Text("Step \(model.setupStep.rawValue + 1) of \(SetupStep.allCases.count)").foregroundStyle(.secondary)
            Surface {
                switch model.setupStep {
                case .welcome: welcome
                case .tailscale: tailscale
                case .connect: connect
                case .commands: CommandsEditorStep(model: model)
                case .finished: finished
                }
            }
            NoticeBar(model: model)
            Spacer(minLength: 0)
            footer
        }
        .padding(28)
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("This app listens to a Mac that runs Snapchat Notify and runs your own Shortcut, program or shell line on this computer when that Mac sees activity.")
            Text("It only receives a short type of event (chat, snap, call, missed call). It never receives message text, and the server never sends commands: what runs here is whatever you set up here.")
            Text("You need Tailscale on both computers, and the server's owner has to approve this device.").foregroundStyle(.secondary)
            Text(model.otherPlatforms).font(.callout.bold())
            Button("Get started") { model.setupStep = .tailscale }.buttonStyle(PillButtonStyle(primary: true))
        }
    }

    private var tailscale: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let mine = model.tailscaleAddress {
                Label("Tailscale looks connected on this Mac (\(mine)).", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else if model.tailscaleInstalled {
                Label("Tailscale is installed, but this Mac isn't connected. Open Tailscale and sign in.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            } else {
                Label("Tailscale isn't installed here yet. Install it from tailscale.com/download and sign in with the same account as the server.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            Text("You can continue without it, but pairing will only work once both computers are on the same Tailscale network.").foregroundStyle(.secondary)
            HStack {
                Button("Back") { model.setupStep = .welcome }.buttonStyle(PillButtonStyle())
                Button("Continue") { model.setupStep = .connect }.buttonStyle(PillButtonStyle(primary: true))
            }
        }
    }

    private var connect: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("On the server Mac, open Snapchat Notify → Remote Devices (Advanced mode), turn Remote on and tap “Start pairing”. Then fill this in.")
            field("Server address", "100.64.0.1:47631", text: $address)
            HStack {
                Button("Check server") { Task { discovered = await model.check(address: address) } }
                    .buttonStyle(PillButtonStyle()).disabled(model.busy != nil)
                if discovered != nil { Label("Server answered", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
            }
            field("Fingerprint shown on the server", "type it from the server's screen", text: $fingerprint)
            Text("Type this yourself from the server's screen rather than pasting a guess. It proves you're talking to your own server.")
                .font(.caption).foregroundStyle(.secondary)
            field("Pairing code", "ABCD-2345", text: $code)
            field("Name for this device", "My laptop", text: $nickname)
            HStack {
                Button("Back") { model.setupStep = .tailscale }.buttonStyle(PillButtonStyle())
                if model.waitingForApproval {
                    Button("Cancel") { model.cancelPairing() }.buttonStyle(PillButtonStyle())
                } else {
                    Button("Pair") { model.pair(address: address, code: code, fingerprint: fingerprint, nickname: nickname, discovered: discovered) }
                        .buttonStyle(PillButtonStyle(primary: true))
                }
            }
            if model.waitingForApproval {
                Text("Ask the server's owner to approve “\(nickname)” on the Remote Devices screen. This waits up to about 5 minutes.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var finished: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("You're paired.").font(.title2.bold())
            Toggle("Listen in the background and start at login", isOn: $listen)
            Text("This adds a small background item for your user only. You can turn it off any time in Settings.").font(.caption).foregroundStyle(.secondary)
            Button("Finish") {
                if listen { model.setListening(true) }
                model.inSetup = false
            }.buttonStyle(PillButtonStyle(primary: true))
        }
    }

    @ViewBuilder private var footer: some View {
        if model.setupStep == .commands {
            HStack {
                Spacer()
                Button("Continue") { model.setupStep = .finished }.buttonStyle(PillButtonStyle(primary: true))
            }
        }
    }

    private func field(_ title: String, _ prompt: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField(prompt, text: text).textFieldStyle(.roundedBorder).autocorrectionDisabled()
        }
    }
}

// MARK: Main

struct MainView: View {
    @ObservedObject var model: RemoteModel
    @ObservedObject var updater: AppUpdater

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $model.tab) {
                ForEach(Tab.allCases) { Label($0.rawValue, systemImage: $0.symbol).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().padding([.horizontal, .top], 20)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch model.tab {
                    case .status: StatusPage(model: model)
                    case .commands: CommandsPage(model: model)
                    case .activity: ActivityPage(model: model)
                    case .settings: SettingsPage(model: model, updater: updater)
                    }
                    NoticeBar(model: model)
                }
                .padding(24)
            }
        }
    }
}

struct StatusPage: View {
    @ObservedObject var model: RemoteModel
    var body: some View {
        let connection = model.connection
        Surface {
            VStack(alignment: .leading, spacing: 8) {
                Label(connection.text, systemImage: symbol(connection.tone)).font(.title3.bold()).foregroundStyle(color(connection.tone))
                if let pairing = model.pairing { Text("Server: \(pairing.server)").foregroundStyle(.secondary) }
                if let status = model.status {
                    if let problem = status.problem { Text(problem).foregroundStyle(.orange) }
                    if let watcher = status.watcher { Text("Server watcher: \(watcher)").foregroundStyle(.secondary) }
                    Text("Commands set up: \(status.commandCount)").foregroundStyle(.secondary)
                }
                HStack {
                    Button("Refresh") { Task { await model.refreshStatus() } }.buttonStyle(PillButtonStyle())
                    if !model.agentRunning {
                        Button("Listen in the background") { model.setListening(true) }.buttonStyle(PillButtonStyle(primary: true))
                    }
                }
            }
        }
    }

    private func symbol(_ tone: ConnectionPresentation.Tone) -> String {
        switch tone {
        case .good: return "checkmark.circle.fill"
        case .working: return "arrow.triangle.2.circlepath"
        case .problem: return "exclamationmark.triangle.fill"
        case .idle: return "pause.circle"
        }
    }

    private func color(_ tone: ConnectionPresentation.Tone) -> Color {
        switch tone {
        case .good: return .green
        case .working: return .primary
        case .problem: return .orange
        case .idle: return .secondary
        }
    }
}

struct ActivityPage: View {
    @ObservedObject var model: RemoteModel
    var body: some View {
        Surface {
            VStack(alignment: .leading, spacing: 8) {
                Text("Recent activity").font(.title3.bold())
                Text("Shows which command ran for which kind of event. No message text, names or program output is kept.")
                    .font(.caption).foregroundStyle(.secondary)
                if model.activity.isEmpty {
                    Text("Nothing yet.").foregroundStyle(.secondary)
                } else {
                    ForEach(model.activity.prefix(100)) { entry in
                        HStack(alignment: .firstTextBaseline) {
                            Text(entry.time, style: .time).monospacedDigit().foregroundStyle(.secondary)
                            Text("\(entry.command) · \(eventTitle(entry.event))")
                            Spacer()
                            Text(entry.reason.map { "\(entry.result): \($0)" } ?? entry.result).foregroundStyle(.secondary)
                        }
                        .font(.callout).accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }
}

struct SettingsPage: View {
    @ObservedObject var model: RemoteModel
    @ObservedObject var updater: AppUpdater
    @State private var confirmForget = false

    var body: some View {
        Surface {
            VStack(alignment: .leading, spacing: 10) {
                Text("Settings").font(.title3.bold())
                Toggle("Listen in the background and start at login", isOn: Binding(get: { model.agentRunning || model.agentInstallation == .current },
                                                                                  set: { model.setListening($0) }))
                if model.agentInstallation == .foreign {
                    Text("A different file uses the background item's name, so it was left alone.").font(.caption).foregroundStyle(.orange)
                }
                Divider()
                if updater.isAvailable {
                    Toggle("Check for updates automatically", isOn: Binding(get: { updater.automaticChecks }, set: { updater.setAutomaticChecks($0) }))
                    Text("You're always asked before anything is installed.").font(.caption).foregroundStyle(.secondary)
                    Button("Check for Updates…") { updater.checkForUpdates() }.buttonStyle(PillButtonStyle()).disabled(!updater.canCheckForUpdates)
                } else {
                    Text("Updates aren't available in this build.").foregroundStyle(.secondary)
                }
                Divider()
                Text("About").font(.headline)
                Text("Snapchat Notify Remote \(model.appVersion), for macOS.").foregroundStyle(.secondary)
                Text(model.otherPlatforms).font(.callout.bold())
                Divider()
                Button("Forget this server…", role: .destructive) { confirmForget = true }.buttonStyle(PillButtonStyle())
                Text("Removes this device's key, the server and your commands from this Mac. The server's owner can also remove the device on their screen.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .confirmationDialog("Forget this server?", isPresented: $confirmForget) {
            Button("Forget", role: .destructive) { Task { await model.forget() } }
        } message: { Text("You would need to pair again to listen.") }
    }
}
