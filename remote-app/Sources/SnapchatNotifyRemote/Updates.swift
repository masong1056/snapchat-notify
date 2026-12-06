import Combine
import Foundation
import Sparkle

/// Wraps Sparkle with its own feed and its own key (set in Info.plist), separate from the Snapchat Notify app.
/// Updates are checked automatically by default, but nothing is downloaded or installed until the person chooses Install.
@MainActor
final class AppUpdater: ObservableObject {
    @Published private(set) var canCheckForUpdates = false
    @Published private(set) var automaticChecks = false
    let isAvailable: Bool
    private let controller: SPUStandardUpdaterController?
    private var observers = Set<AnyCancellable>()

    /// A real packaged app with a feed and a real public key. The placeholder key used before release keeps this off.
    nonisolated static var shouldStart: Bool {
        let info = Bundle.main.infoDictionary ?? [:]
        guard Bundle.main.bundleURL.pathExtension == "app", info["SUFeedURL"] is String,
              let key = info["SUPublicEDKey"] as? String else { return false }
        return key.range(of: "^[A-Za-z0-9+/]{43}=$", options: .regularExpression) != nil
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
