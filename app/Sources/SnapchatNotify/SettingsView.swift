import SwiftUI
import SnapCore

struct MonitoringControls: View {
    @EnvironmentObject private var model: AppModel
    @State private var stopConfirmation = false
    @State private var restartConfirmation = false
    var body: some View {
        HStack {
            Button("Start") { Task { await model.runControl("start") } }
            Button("Stop") { stopConfirmation = true }
            Button("Restart") { restartConfirmation = true }
            Button("Open Snapchat Web") { Task { await model.runControl("open") } }
        }
        .disabled(model.busy || model.fixtureMode || model.migrationBlocked)
        .alert("Stop monitoring?", isPresented: $stopConfirmation) {
            Button("Stop monitoring", role: .destructive) { Task { await model.runControl("stop") } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Both agents will be unloaded for this login. Monitoring will be off and notifications may be missed. The agents remain installed and resume at the next login.")
        }
        .alert("Restart monitoring?", isPresented: $restartConfirmation) {
            Button("Restart") { Task { await model.runControl("restart") } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Chrome and the watcher will restart. Events during the gap may be missed.")
        }
    }
}

struct MenuMonitoringControls: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        Button("Start") { Task { await model.runControl("start") } }.disabled(model.busy || model.fixtureMode || model.migrationBlocked)
        Button("Stop…") {
            if confirm("Stop monitoring?", "Both agents will be unloaded for this login. Monitoring will be off; notifications may be missed. The plists remain installed and resume at next login.", "Stop") {
                Task { await model.runControl("stop") }
            }
        }.disabled(model.busy || model.fixtureMode || model.migrationBlocked)
        Button("Restart…") {
            if confirm("Restart monitoring?", "Chrome and the watcher will restart; events during the gap may be missed.", "Restart") {
                Task { await model.runControl("restart") }
            }
        }.disabled(model.busy || model.fixtureMode || model.migrationBlocked)
        Button("Open Snapchat Web") { Task { await model.runControl("open") } }.disabled(model.busy || model.fixtureMode || model.migrationBlocked)
    }

    private func confirm(_ title: String, _ detail: String, _ action: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: action)
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }
}

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var document: ConfigDocument?
    @State private var draft: SettingsDraft?
    @State private var error: String?
    @State private var showReview = false
    @State private var showTarget = false
    @State private var confirmTarget = false
    @State private var targetInput = ""

    var body: some View {
        ScrollView {
          VStack(alignment: .leading, spacing: 12) {
            Text("Settings").font(.largeTitle.bold())
            Text("Nothing is changed until you review and apply. Applying restarts only the watcher; events may be missed during the gap.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let error { Text(error).foregroundStyle(.red) }
            if let message = model.operationMessage { Text(message).foregroundStyle(.secondary) }
            if let diagnostic = model.settingsDiagnostic {
                Button("Copy diagnostic details") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(diagnostic, forType: .string)
                }
            }
            if let document, draft != nil {
                Form {
                    SettingsFields(draft: Binding(get: { draft! }, set: { draft = $0 }))
                    Section("Target") {
                        Text("The target UUID is hidden.")
                        Button("Change target…") { targetInput = ""; showTarget = true }
                        if draft?.newTarget != nil {
                            Text("A new target is staged.").foregroundStyle(.orange)
                            Button("Discard target change") { draft?.newTarget = nil }
                        }
                    }
                }
                HStack {
                    Button("Reload") { load() }
                    Button("Review changes…") {
                        do {
                            try document.validate(draft!)
                            if document.changes(draft!).isEmpty { error = "No settings have changed." }
                            else { error = nil; showReview = true }
                        } catch { self.error = error.localizedDescription }
                    }
                }.disabled(model.busy || model.migrationBlocked)
            } else {
                Button("Reload settings") { load() }.disabled(model.busy)
            }
          }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: model.checkout) { load() }
        .sheet(isPresented: $showTarget) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Change target").font(.title2.bold())
                Text("Paste a UUID. It is hidden here and in the review. Confirming stages it; applying will restart the watcher and may miss events.")
                SecureField("Target UUID", text: $targetInput).textFieldStyle(.roundedBorder)
                HStack {
                    Button("Cancel") { targetInput = ""; showTarget = false }
                    Button("Continue…") {
                        let pattern = #"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"#
                        if targetInput.range(of: pattern, options: .regularExpression) == nil {
                            error = "Target must be a UUID."
                        } else { error = nil; confirmTarget = true }
                    }
                }
                if let error { Text(error).foregroundStyle(.red) }
            }.padding(24).frame(width: 440)
            .alert("Confirm target change?", isPresented: $confirmTarget) {
                Button("Stage target change") {
                    draft?.newTarget = targetInput
                    targetInput = ""
                    showTarget = false
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The UUID and its trigger confirmation will both change after you review and apply. Only choose a target you have verified.")
            }
        }
        .sheet(isPresented: $showReview) {
            if let document, let draft {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Review changes").font(.title2.bold())
                    Text("Applying restarts only the watcher. Events during the restart gap may be missed.")
                    List(document.changes(draft), id: \.field) { change in
                        VStack(alignment: .leading) {
                            Text(change.field).bold()
                            Text("\(change.oldValue) → \(change.newValue)").textSelection(.enabled)
                        }
                    }
                    HStack {
                        Button("Cancel") { showReview = false }
                        Button("Apply") {
                            showReview = false
                            Task { if await model.applySettings(document, draft: draft) { load() } }
                        }.disabled(model.busy || model.fixtureMode || model.migrationBlocked)
                    }
                    if model.fixtureMode { Text("Fixture mode: apply is disabled.").foregroundStyle(.secondary) }
                }.padding(24).frame(width: 550, height: 420)
            }
        }
    }

    private func load() {
        guard let checkout = model.checkout else { return }
        do {
            let loaded = try SettingsStore(checkout: checkout).load()
            document = loaded
            draft = loaded.initial
            error = nil
        } catch { document = nil; draft = nil; self.error = error.localizedDescription }
    }
}

struct SettingsFields: View {
    @Binding var draft: SettingsDraft
    private let choices = [("chat", "Chat"), ("snap", "Snap"), ("calling", "Calling"), ("missed_call", "Missed call")]
    var body: some View {
        Section("Automation trigger") {
            Toggle("Enabled", isOn: $draft.triggerEnabled)
            Toggle("Dry run", isOn: $draft.triggerDryRun)
            ForEach(choices, id: \.0) { type, label in
                Toggle(label, isOn: Binding(get: { draft.eventTypes.contains(type) }, set: { enabled in
                    if enabled && !draft.eventTypes.contains(type) { draft.eventTypes.append(type) }
                    if !enabled { draft.eventTypes.removeAll { $0 == type } }
                }))
            }
            if draft.eventTypes.contains("typing") || draft.eventTypes.contains("unrecognized") {
                Text("Typing or unrecognized triggers are already enabled and will be preserved. Change these in the config file if needed.")
                    .foregroundStyle(.orange)
            }
            TextField("Shortcut name", text: $draft.shortcut)
            TextField("Script path (absolute)", text: $draft.script)
            TextField("Cooldown (seconds)", text: $draft.triggerCooldown)
            TextField("Timeout (seconds)", text: $draft.triggerTimeout)
        }
        Section("Monitoring alerts") {
            TextField("Gap threshold (seconds)", text: $draft.gap)
            Toggle("Alerts enabled", isOn: $draft.alertsEnabled)
            Toggle("Alerts dry run", isOn: $draft.alertsDryRun)
            TextField("Alert cooldown (seconds)", text: $draft.alertsCooldown)
            TextField("Alert timeout (seconds)", text: $draft.alertsTimeout)
        }
    }
}
