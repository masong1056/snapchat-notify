import Combine
import SwiftUI
import SnapCore

@MainActor
final class RemoteDevicesModel: ObservableObject {
    @Published var snapshot: RemoteSnapshot?
    @Published var error: String?
    @Published var working = false
    @Published var notice: String?
    private var checkout: URL?
    private var refreshing = false

    func configure(checkout: URL?) {
        guard self.checkout != checkout else { return }
        self.checkout = checkout
        snapshot = nil
        error = nil
    }

    private func client() -> RemoteAdminClient? { checkout.map { RemoteAdminClient(checkout: $0) } }

    func refresh() async {
        guard !refreshing, !working, let client = client() else { return }
        refreshing = true
        defer { refreshing = false }
        let result = await Task.detached(priority: .utility) { Result { try client.snapshot() } }.value
        guard !working else { return }
        switch result {
        case .success(let value): snapshot = value; error = nil
        case .failure(let failure): error = (failure as? RemoteAdminError)?.errorDescription ?? RemoteAdminError.failed.errorDescription
        }
    }

    /// Runs one change, then reloads. The message (if any) is shown once.
    func perform(success: String? = nil, _ operation: @escaping @Sendable (RemoteAdminClient) throws -> Void) async {
        guard !working, let client = client() else { return }
        working = true
        notice = nil
        let result = await Task.detached(priority: .userInitiated) { Result { try operation(client) } }.value
        working = false
        switch result {
        case .success: notice = success; error = nil
        case .failure(let failure): error = (failure as? RemoteAdminError)?.errorDescription ?? RemoteAdminError.failed.errorDescription
        }
        await refresh()
    }
}

struct RemoteDevicesView: View {
    @EnvironmentObject private var app: AppModel
    @StateObject private var model = RemoteDevicesModel()
    @State private var confirmEnable = false
    @State private var forgetDevice: RemoteSnapshot.Device?
    @State private var forgetAll = false
    @State private var labels: [String: String] = [:]
    @State private var now = Date()
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var blocked: Bool { app.fixtureMode || app.migrationBlocked || app.busy }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Remote Devices").font(.largeTitle.bold())
                Text("Let your other computers know when someone you watch has activity, so they can run their own actions. Remote is off until you turn it on, only works over your Tailscale network, and never sends message text or the person’s Snapchat name.")
                    .foregroundStyle(.secondary)
                if app.fixtureMode {
                    Text("Fixture mode: Remote settings are disabled.").foregroundStyle(.secondary)
                }
                if let error = model.error { Text(error).foregroundStyle(.orange).accessibilityLabel("Remote problem: \(error)") }
                if let notice = model.notice { Text(notice).foregroundStyle(.secondary) }
                switchSection
                if let snapshot = model.snapshot, snapshot.enabled {
                    pairingSection(snapshot)
                    pendingSection(snapshot)
                    devicesSection(snapshot)
                    targetsSection(snapshot)
                }
                helpSection
            }
            .padding(.bottom, 24)
        }
        .task(id: app.checkout) {
            model.configure(checkout: app.fixtureMode ? nil : app.checkout)
            while !Task.isCancelled {
                await model.refresh()
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
        .onReceive(tick) { now = $0 }
        .confirmationDialog("Turn on Remote?", isPresented: $confirmEnable, titleVisibility: .visible) {
            Button("Turn on Remote") { Task { await model.perform(success: "Remote is on. Add a device to pair it.") { try $0.enable() } } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This Mac will listen on your Tailscale address only. No device can connect until you pair it and approve it here.")
        }
        .confirmationDialog(forgetDevice.map { "Forget “\($0.nickname)”?" } ?? "Forget device?",
                            isPresented: Binding(get: { forgetDevice != nil }, set: { if !$0 { forgetDevice = nil } }),
                            titleVisibility: .visible) {
            Button("Forget device", role: .destructive) {
                if let device = forgetDevice {
                    Task { await model.perform(success: "Device forgotten. It can no longer connect.") { try $0.forget(device.id) } }
                }
                forgetDevice = nil
            }
            Button("Cancel", role: .cancel) { forgetDevice = nil }
        } message: { Text("It is disconnected within a few seconds and must be paired and approved again to come back.") }
        .confirmationDialog("Forget all devices?", isPresented: $forgetAll, titleVisibility: .visible) {
            Button("Forget all devices", role: .destructive) {
                let ids = (model.snapshot?.devices ?? []).map(\.id)
                Task { await model.perform(success: "All devices forgotten.") { client in for id in ids { try client.forget(id) } } }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Every paired device is disconnected and must be paired again.") }
    }

    private var switchSection: some View {
        let snapshot = model.snapshot ?? .off
        return AppSurface {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("Allow remote devices", isOn: Binding(
                    get: { snapshot.enabled },
                    set: { turnOn in
                        if turnOn { confirmEnable = true }
                        else { Task { await model.perform(success: "Remote is off. Paired devices are kept.") { try $0.disable() } } }
                    }))
                    .toggleStyle(.switch)
                    .font(.headline)
                    .disabled(blocked || model.working || model.snapshot == nil)
                Text(model.snapshot == nil && model.error == nil ? "Checking…" : RemotePresentation.statusText(snapshot))
                    .foregroundStyle(.secondary)
                if snapshot.enabled {
                    if let endpoint = RemotePresentation.endpoint(snapshot) {
                        LabeledContent("This Mac’s address") { Text(endpoint).textSelection(.enabled).monospaced() }
                    }
                    if let fingerprint = snapshot.fingerprint {
                        LabeledContent("Fingerprint") { Text(fingerprint).textSelection(.enabled).monospaced() }
                    }
                    Button("Restart Remote") { Task { await model.perform(success: "Remote was restarted.") { try $0.restartGateway() } } }
                        .buttonStyle(VioletButtonStyle())
                        .disabled(blocked || model.working)
                        .help("Use this after a runtime update, or if Remote reports a problem.")
                }
            }
        }
    }

    private func pairingSection(_ snapshot: RemoteSnapshot) -> some View {
        AppSurface {
            VStack(alignment: .leading, spacing: 10) {
                Text("Add a device").font(.headline)
                if let pairing = snapshot.pairing {
                    let left = RemotePresentation.secondsLeft(pairing, now: now)
                    Text(pairing.code).font(.system(size: 34, weight: .bold, design: .monospaced)).textSelection(.enabled)
                        .accessibilityLabel("Pairing code \(pairing.code.replacingOccurrences(of: "-", with: " dash "))")
                    Text("Valid for \(RemotePresentation.countdown(left)), one use. On the other computer, enter this code and \(RemotePresentation.endpoint(snapshot) ?? "this Mac’s Tailscale address"). Check that it shows the same fingerprint, then approve it below.")
                        .foregroundStyle(.secondary)
                    Button("Cancel code") { Task { await model.perform { try $0.cancelPairing() } } }
                        .buttonStyle(VioletButtonStyle()).disabled(blocked || model.working)
                } else {
                    Text("Make a one-time code, then enter it in Snapchat Notify Remote on the other computer. The Remote app is available for macOS only for now; Windows and Linux: coming later (not available in 1.2.0).")
                        .foregroundStyle(.secondary)
                    Button("Show a pairing code") { Task { await model.perform { try $0.startPairing() } } }
                        .buttonStyle(VioletButtonStyle(primary: true))
                        .disabled(blocked || model.working || RemotePresentation.health(snapshot) != .running)
                    if RemotePresentation.health(snapshot) != .running {
                        Text("Available once Remote is listening.").foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    @ViewBuilder private func pendingSection(_ snapshot: RemoteSnapshot) -> some View {
        if !snapshot.pending.isEmpty {
            AppSurface {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Waiting for your approval").font(.headline)
                    Text("Only approve a device you are setting up yourself.").foregroundStyle(.secondary)
                    ForEach(snapshot.pending) { request in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(request.nickname).font(.headline)
                            Text("\(request.hostname) · \(request.os) · client \(request.clientVersion)").foregroundStyle(.secondary)
                            HStack {
                                Button("Approve") { Task { await model.perform(success: "Approved “\(request.nickname)”.") { try $0.approve(request.id) } } }
                                    .buttonStyle(VioletButtonStyle(primary: true))
                                Button("Deny") { Task { await model.perform(success: "Denied.") { try $0.deny(request.id) } } }
                                    .buttonStyle(VioletButtonStyle())
                            }.disabled(blocked || model.working)
                        }
                    }
                }
            }
        }
    }

    private func devicesSection(_ snapshot: RemoteSnapshot) -> some View {
        AppSurface {
            VStack(alignment: .leading, spacing: 10) {
                Text("Paired devices").font(.headline)
                if snapshot.devices.isEmpty { Text("No devices are paired.").foregroundStyle(.secondary) }
                ForEach(snapshot.devices) { device in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(device.nickname).font(.headline)
                            Text("\(device.hostname) · \(device.os) · client \(device.clientVersion)").foregroundStyle(.secondary)
                            Text(RemotePresentation.lastSeen(device.lastSeen, now: now)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Forget") { forgetDevice = device }
                            .buttonStyle(VioletButtonStyle()).disabled(blocked || model.working)
                            .accessibilityLabel("Forget \(device.nickname)")
                    }
                }
                if snapshot.devices.count > 1 {
                    Button("Forget all devices…") { forgetAll = true }
                        .buttonStyle(VioletButtonStyle()).disabled(blocked || model.working)
                }
            }
        }
    }

    private func targetsSection(_ snapshot: RemoteSnapshot) -> some View {
        AppSurface {
            VStack(alignment: .leading, spacing: 10) {
                Text("Who devices are told about").font(.headline)
                Text("Devices only get the label you choose here (for example “Work friend”), never the Snapchat name. Without a label a device just sees an anonymous ID.")
                    .foregroundStyle(.secondary)
                if snapshot.targets.isEmpty { Text("No watched people are set up yet.").foregroundStyle(.secondary) }
                ForEach(snapshot.targets) { target in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(target.localName ?? "Watched person").font(.headline)
                        if !target.enabled { Text("Not being watched right now, so nothing is sent.").foregroundStyle(.secondary) }
                        HStack {
                            TextField("Label sent to devices", text: Binding(
                                get: { labels[target.id] ?? target.label ?? "" },
                                set: { labels[target.id] = String($0.prefix(64)) }))
                                .textFieldStyle(.roundedBorder)
                            Button("Save label") {
                                let value = labels[target.id] ?? target.label ?? ""
                                Task {
                                    await model.perform(success: "Label saved.") { try $0.setLabel(target: target.id, label: value) }
                                    labels[target.id] = nil
                                }
                            }
                            .buttonStyle(VioletButtonStyle())
                            .disabled(blocked || model.working || (labels[target.id] ?? target.label ?? "") == (target.label ?? ""))
                        }
                    }
                }
            }
        }
    }

    private var helpSection: some View {
        Text("Remote uses a pinned certificate and a one-time code you approve here. Forgetting a device cuts it off straight away. Remote never uses Tailscale Funnel or the public internet. See the Remote section of the README for setup steps and what it can and can’t do.")
            .font(.footnote).foregroundStyle(.secondary)
    }
}
