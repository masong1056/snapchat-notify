import SwiftUI
import SnapCore

struct UninstallSection: View {
    @EnvironmentObject private var model: AppModel
    @State private var showReview = false
    var body: some View {
        AppSurface {
            VStack(alignment: .leading, spacing: 10) {
                Text("Remove Snapchat Notify data").font(.headline)
                Text("Stop monitoring and remove this app's local setup. The app itself will stay.")
                    .foregroundStyle(.secondary)
                if !model.managedUninstallAvailable {
                    Text("Removal is available only for managed installations. Your older setup must be reviewed manually.")
                        .foregroundStyle(.secondary)
                }
                Button("Review removal…") { showReview = true }
                    .disabled(model.busy || model.contactsLoading || model.migrationBlocked || model.fixtureMode || !model.managedUninstallAvailable)
            }
        }
        .sheet(isPresented: $showReview) {
            UninstallReviewView(isPresented: $showReview)
        }
    }
}

private struct UninstallReviewView: View {
    @EnvironmentObject private var model: AppModel
    @Binding var isPresented: Bool
    @State private var start = ProcessInfo.processInfo.systemUptime
    @State private var understandsData = false
    @State private var understandsSignOut = false
    @State private var confirm = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Remove app data?").font(.title2.bold())
                Text("This stops monitoring and removes the app's managed settings, saved people, history, logs, backups and separate Snapchat browser. You will be signed out in that browser.")
                Text("Left in place: the app, your Apple Shortcuts, regular Chrome, Chrome and system caches, any older checkout and ~/SnapChrome. Review those manually in Finder if you choose; the app will not delete them. An older setup left on this Mac may prevent a new setup from starting.")
                    .foregroundStyle(.secondary)
                Button("Export my settings first…") { model.exportSettings() }
                    .disabled(model.busy)
                Text("Export saves basic switches, activity types and timing settings only. It excludes names, IDs, Shortcut and script names, and passwords. It cannot restore the complete setup.")
                    .font(.caption).foregroundStyle(.secondary)
                if let error = model.uninstallError { Text(error).foregroundStyle(.red) }
                Toggle("I understand the managed data and history will be deleted.", isOn: $understandsData)
                Toggle("I understand the separate Snapchat browser will be signed out.", isOn: $understandsSignOut)
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    let remaining = max(0, 10 - Int(ProcessInfo.processInfo.systemUptime - start))
                    HStack {
                        Button("Cancel") { isPresented = false }
                        Button(remaining > 0 ? "Wait \(remaining) seconds" : "Remove data…", role: .destructive) {
                            confirm = true
                        }
                        .disabled(remaining > 0 || !understandsData || !understandsSignOut || model.busy)
                    }
                }
            }.padding(24).frame(width: 570, alignment: .leading)
        }
        .onAppear { start = ProcessInfo.processInfo.systemUptime; model.uninstallError = nil }
        .alert("Permanently remove app data?", isPresented: $confirm) {
            Button("Remove data", role: .destructive) {
                isPresented = false
                Task { await model.uninstall() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This cannot be undone. Monitoring stops, and the separate Snapchat browser and saved history are deleted.")
        }
    }
}

struct RemovalRecoveryView: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Removal needs attention").font(.largeTitle.bold())
            Text("Removal was interrupted. Some files or monitoring services may already be gone. Your other Chrome data, older setup and Shortcuts are left alone.")
            if let error = model.uninstallError { Text(error).foregroundStyle(.orange).textSelection(.enabled) }
            Button("Resume removal") { Task { await model.uninstall() } }
                .disabled(model.busy || model.fixtureMode)
            if model.busy { ProgressView("Removing…") }
        }.frame(maxWidth: 620, alignment: .leading).padding(32)
    }
}

struct RemovalCompleteView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("App data removed").font(.largeTitle.bold())
            Text("Monitoring is stopped. The app is still here. Quit and reopen it to begin setup again if no older setup is present.")
            Text("Your Shortcuts, regular Chrome, caches and any older setup were left in place.")
                .foregroundStyle(.secondary)
            Button("Quit") { NSApplication.shared.terminate(nil) }
        }.frame(maxWidth: 620, alignment: .leading).padding(32)
    }
}
