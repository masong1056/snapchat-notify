import Combine
import Foundation
import Sparkle
import SwiftUI

/// Wraps Sparkle. Updates are checked automatically by default, but an update is never downloaded or installed
/// without the user choosing Install in Sparkle's window. Sparkle's system profile is not sent.
@MainActor
final class AppUpdater: ObservableObject {
    @Published private(set) var canCheckForUpdates = false
    @Published private(set) var automaticChecks = false
    let isAvailable: Bool
    private let controller: SPUStandardUpdaterController?
    private var observers = Set<AnyCancellable>()

    /// Sparkle needs a real app bundle with a feed and public key, and fixture runs must stay offline.
    nonisolated static var shouldStart: Bool {
        let info = Bundle.main.infoDictionary ?? [:]
        let fixture = CommandLine.arguments.contains("--fixture")
            || ProcessInfo.processInfo.environment["SNAP_NOTIFY_FIXTURE_CHECKOUT"] != nil
        return !fixture && Bundle.main.bundleURL.pathExtension == "app"
            && info["SUFeedURL"] is String && info["SUPublicEDKey"] is String
    }

    init(start: Bool = AppUpdater.shouldStart) {
        guard start else {
            controller = nil
            isAvailable = false
            return
        }
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        controller.updater.automaticallyDownloadsUpdates = false
        self.controller = controller
        isAvailable = true
        automaticChecks = controller.updater.automaticallyChecksForUpdates
        controller.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: DispatchQueue.main).sink { [weak self] in self?.canCheckForUpdates = $0 }.store(in: &observers)
        controller.updater.publisher(for: \.automaticallyChecksForUpdates)
            .receive(on: DispatchQueue.main).sink { [weak self] in self?.automaticChecks = $0 }.store(in: &observers)
    }

    func checkForUpdates() { controller?.checkForUpdates(nil) }

    func setAutomaticChecks(_ enabled: Bool) {
        controller?.updater.automaticallyChecksForUpdates = enabled
        automaticChecks = enabled
    }
}

struct CheckForUpdatesButton: View {
    @ObservedObject var updater: AppUpdater
    var body: some View {
        Button("Check for Updates…") { updater.checkForUpdates() }
            .disabled(!updater.isAvailable || !updater.canCheckForUpdates)
    }
}

struct UpdatesSection: View {
    @EnvironmentObject private var updater: AppUpdater
    var body: some View {
        AppSurface {
            VStack(alignment: .leading, spacing: 10) {
                Text("Updates").font(.headline)
                if updater.isAvailable {
                    Toggle("Check for updates automatically", isOn: Binding(
                        get: { updater.automaticChecks }, set: { updater.setAutomaticChecks($0) }))
                    Text("About once a day the app asks GitHub whether a newer version exists. Nothing is downloaded or installed until you choose Install, and the update must carry this app's signing key. The request is an ordinary web request, so GitHub sees your IP address; no names, settings or Snapchat data are sent.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button("Check now…") { updater.checkForUpdates() }
                        .disabled(!updater.canCheckForUpdates)
                    Text("An app update does not change the monitoring runtime already installed. If Advanced ▸ Diagnostics reports a difference afterwards, review the runtime update there.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Updates are not available in this run (a test fixture or a build that is not packaged as an app). Install a new version from the Releases page on GitHub.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
