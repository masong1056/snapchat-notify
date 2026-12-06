import RemoteCore
import SwiftUI

@main
struct SnapchatNotifyRemoteApp: App {
    @StateObject private var model = RemoteModel()
    @StateObject private var updater = AppUpdater()

    var body: some Scene {
        Window("Snapchat Notify Remote", id: "main") {
            RootView(model: model, updater: updater)
        }
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About Snapchat Notify Remote") {
                    NSApp.orderFrontStandardAboutPanel(options: [.credits: NSAttributedString(string: model.otherPlatforms)])
                    NSApp.activate(ignoringOtherApps: true)
                }
                Button("Check for Updates…") { updater.checkForUpdates() }
                    .disabled(!updater.isAvailable || !updater.canCheckForUpdates)
            }
        }
        MenuBarExtra("Snapchat Notify Remote", systemImage: "antenna.radiowaves.left.and.right") {
            MenuContent(model: model)
        }
    }
}

struct MenuContent: View {
    @ObservedObject var model: RemoteModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(model.connection.text)
        Divider()
        Button("Open Snapchat Notify Remote") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        Button("Quit") { NSApp.terminate(nil) }
    }
}
