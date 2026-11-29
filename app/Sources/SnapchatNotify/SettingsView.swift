import SwiftUI
import SnapCore

struct MonitoringControls: View {
    @EnvironmentObject private var model: AppModel
    @State private var stopConfirmation = false
    @State private var restartConfirmation = false
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack { buttons }
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Button("Start") { Task { await model.runControl("start") } }
                    Button("Stop") { stopConfirmation = true }
                    Button("Restart") { restartConfirmation = true }
                }
                Button("Open Snapchat Web") { Task { await model.runControl("open") } }
                    .buttonStyle(VioletButtonStyle(primary: true))
            }
        }
        .buttonStyle(VioletButtonStyle())
        .disabled(model.busy || model.fixtureMode || model.migrationBlocked)
        .alert("Stop monitoring?", isPresented: $stopConfirmation) {
            Button("Stop monitoring", role: .destructive) { Task { await model.runControl("stop") } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Monitoring will stop for now, and activity may be missed. It resumes when you start it or sign in to this Mac again.")
        }
        .alert("Restart monitoring?", isPresented: $restartConfirmation) {
            Button("Restart") { Task { await model.runControl("restart") } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Monitoring and the browser will restart. Activity during the interruption may be missed.")
        }
    }
    @ViewBuilder private var buttons: some View {
        Button("Start") { Task { await model.runControl("start") } }
        Button("Stop") { stopConfirmation = true }
        Button("Restart") { restartConfirmation = true }
        Button("Open Snapchat Web") { Task { await model.runControl("open") } }
            .buttonStyle(VioletButtonStyle(primary: true))
    }
}

struct MenuMonitoringControls: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        Button("Start") { Task { await model.runControl("start") } }.disabled(model.busy || model.fixtureMode || model.migrationBlocked)
        Button("Stop…") {
            if confirm("Stop monitoring?", "Monitoring will stop for now and activity may be missed. It resumes when you start it or sign in to this Mac again.", "Stop") {
                Task { await model.runControl("stop") }
            }
        }.disabled(model.busy || model.fixtureMode || model.migrationBlocked)
        Button("Restart…") {
            if confirm("Restart monitoring?", "Monitoring and the browser will restart; activity during the interruption may be missed.", "Restart") {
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
    let mode: InterfaceMode
    @State private var document: ConfigDocument?
    @State private var draft: SettingsDraft?
    @State private var error: String?
    @State private var reviewMessage: String?
    @State private var showReview = false
    @State private var confirmReload = false
    @State private var addHandle = ""
    @State private var manualUUID = ""
    @State private var manualName = ""
    @State private var confirmingPerson: Int?
    @State private var personToAdd: WatchedTarget?

    var body: some View {
      GeometryReader { geometry in
        ScrollView {
          VStack(alignment: .leading, spacing: 12) {
            Text("Settings").font(.largeTitle.bold())
            Text(mode == .simple ?
                 "Changes take effect only after you review and apply them. Monitoring briefly restarts, so activity may be missed." :
                 "Nothing is changed until you review and apply. Applying restarts only the watcher; events may be missed during the gap.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let error { Text(mode == .simple ? "Settings need attention. Review the details in Advanced." : error).foregroundStyle(.red) }
            if let reviewMessage { Text(reviewMessage).foregroundStyle(.secondary) }
            if let message = model.operationMessage {
                Text(mode == .simple ? (model.operationNeedsAttention ? "The last action needs attention." : "Check the current status for the last request.") : message)
                    .foregroundStyle(.secondary)
            }
            if mode == .advanced, let diagnostic = model.settingsDiagnostic {
                Button("Copy diagnostic details") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(diagnostic, forType: .string)
                }
            }
            if let document, draft != nil {
                Form {
                    SettingsFields(draft: Binding(get: { draft! }, set: { draft = $0 }),
                                   mode: mode, contentWidth: geometry.size.width)
                    Section("Watched people") {
                        Text(mode == .simple ?
                             "People are matched using conversation signals, not verified identities. Group conversations may be confusing." :
                             "Each person uses a notification UUID candidate, not a verified contact ID. Group conversations may be ambiguous.")
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: max(0, geometry.size.width - 180), alignment: .leading)
                        ForEach(draft!.targets.indices, id: \.self) { index in
                            if let targets = draft?.targets, targets.indices.contains(index) {
                                let person = targets[index]
                                HStack {
                                    Toggle(personLabel(person, index: index), isOn: Binding(
                                        get: { draft?.targets.indices.contains(index) == true ? draft!.targets[index].enabled : false },
                                        set: { value in
                                            if draft?.targets.indices.contains(index) == true { draft?.targets[index].enabled = value }
                                        }))
                                    if !person.confirmed {
                                        Text("Not confirmed").font(.caption).foregroundStyle(.orange)
                                        Button("Confirm…") { confirmingPerson = index }
                                            .disabled(UUID(uuidString: person.uuid) == nil)
                                    }
                                    Button("Remove") {
                                        if draft?.targets.indices.contains(index) == true { draft?.targets.remove(at: index) }
                                    }
                                    .accessibilityLabel("Remove \(personLabel(person, index: index))")
                                }
                            }
                        }
                        if draft!.targets.isEmpty { Text("No people selected.").foregroundStyle(.secondary) }
                        if draft!.targets.contains(where: { $0.uuid.isEmpty && $0.handle == nil }) {
                            Text("A name-only selection must be removed and re-added from observed people before changing this list.")
                                .foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Picker("Add observed person", selection: $addHandle) {
                            Text("Choose a person").tag("")
                            ForEach((model.contacts?.contacts ?? []).filter { contact in
                                !contact.selected && !draft!.targets.contains(where: { $0.handle == contact.handle })
                            }) { contact in
                                Text(contactDisplay(contact, among: model.contacts?.contacts ?? [])).tag(contact.handle)
                            }
                        }
                        Button("Add person") {
                            if let contact = model.contacts?.contacts.first(where: { $0.handle == addHandle }) {
                                personToAdd = WatchedTarget(uuid: "", displayName: contact.displayName,
                                    confirmed: true, handle: contact.handle)
                            }
                        }.disabled(addHandle.isEmpty || draft!.targets.count >= 10)
                        if mode == .advanced {
                            TextField("Target UUID candidate", text: $manualUUID)
                            TextField("Name (optional)", text: $manualName)
                            Button("Add UUID candidate") {
                                personToAdd = WatchedTarget(uuid: manualUUID.trimmingCharacters(in: .whitespacesAndNewlines),
                                    displayName: manualName.trimmingCharacters(in: .whitespacesAndNewlines), confirmed: true)
                            }.disabled(UUID(uuidString: manualUUID.trimmingCharacters(in: .whitespacesAndNewlines)) == nil || draft!.targets.count >= 10)
                            Text("Confirm the candidate belongs to the intended conversation before applying.")
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: max(0, geometry.size.width - 180), alignment: .leading)
                        }
                        if draft!.targets != document.initial.targets {
                            Text("Changes to watched people are not applied yet.").foregroundStyle(.orange)
                            Button("Discard people changes") { draft!.targets = document.initial.targets }
                        }
                        Text("Find people in People. Up to 10 can be selected. All use the same automatic actions.")
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: max(0, geometry.size.width - 180), alignment: .leading)
                    }
                }
                .scrollContentBackground(.hidden)
                HStack {
                    Button("Reload") {
                        if document.changes(draft!).isEmpty { load() } else { confirmReload = true }
                    }
                    Button("Review changes…") {
                        do {
                            let changes = try document.reviewChanges(draft!)
                            error = nil
                            reviewMessage = changes.isEmpty ? "No changes to review." : nil
                            showReview = !changes.isEmpty
                        } catch { reviewMessage = nil; self.error = error.localizedDescription }
                    }
                }.disabled(model.busy || model.contactsLoading || model.migrationBlocked)
            } else {
                if error == nil { Text("Settings are unavailable until a checkout is selected.").foregroundStyle(.secondary) }
                Button("Reload settings") { load() }.disabled(model.busy)
            }
          }.frame(width: geometry.size.width, alignment: .leading)
        }
      }
        .task(id: model.checkout) { load() }
        .onChange(of: draft) {
            reviewMessage = nil
            if let document, let draft, let checkout = model.checkout {
                model.pendingSettings = document.changes(draft).isEmpty ? nil : (checkout, document, draft)
            }
        }
        .onChange(of: error) { model.settingsLocalError = error != nil }
        .alert("Discard unapplied settings?", isPresented: $confirmReload) {
            Button("Discard and reload", role: .destructive) { model.pendingSettings = nil; load() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Your unapplied changes will be lost.") }
        .alert("Confirm conversation signal?", isPresented: Binding(
            get: { confirmingPerson != nil }, set: { if !$0 { confirmingPerson = nil } })) {
            Button("Confirm") {
                if let index = confirmingPerson, draft?.targets.indices.contains(index) == true {
                    draft?.targets[index].confirmed = true
                }
                confirmingPerson = nil
            }
            Button("Cancel", role: .cancel) { confirmingPerson = nil }
        } message: {
            Text("Only confirm if you checked that this signal is associated with the intended conversation. It does not prove a person’s identity.")
        }
        .alert("Add this person?", isPresented: Binding(
            get: { personToAdd != nil }, set: { if !$0 { personToAdd = nil } })) {
            Button("Confirm and stage") {
                if let personToAdd { draft?.targets.append(personToAdd) }
                personToAdd = nil
                addHandle = ""
                manualUUID = ""
                manualName = ""
            }
            Button("Cancel", role: .cancel) { personToAdd = nil }
        } message: {
            Text("Confirm that you checked this conversation signal. It is not proof of a person’s identity. Changes take effect only after review and apply.")
        }
        .sheet(isPresented: $showReview) {
            if let document, let draft {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Review changes").font(.title2.bold())
                    Text(mode == .simple ? "Monitoring briefly restarts. Activity during the interruption may be missed." :
                         "Applying restarts only the watcher. Events during the restart gap may be missed.")
                    List(document.changes(draft), id: \.field) { change in
                        VStack(alignment: .leading) {
                            Text(change.field).bold()
                            if change.field == "Target", let handle = draft.targetHandle,
                               let contact = model.contacts?.contacts.first(where: { $0.handle == handle }) {
                                Text("\(model.selectedContactName) → \(contactDisplay(contact, among: model.contacts?.contacts ?? []))")
                            } else if change.field == "Target", mode == .advanced, let target = draft.newTarget {
                                Text("Current target → \(target)").textSelection(.enabled)
                            } else {
                                Text("\(change.oldValue) → \(change.newValue)").textSelection(.enabled)
                            }
                        }
                    }
                    HStack {
                        Button("Cancel") { showReview = false }
                        Button("Apply") {
                            showReview = false
                            Task { if await model.applySettings(document, draft: draft) { model.pendingSettings = nil; load() } }
                        }.disabled(model.busy || model.contactsLoading || model.fixtureMode || model.migrationBlocked)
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
            if let pending = model.pendingSettings, pending.checkout == checkout {
                document = pending.document
                draft = pending.draft
            } else {
                document = loaded
                draft = loaded.initial
            }
            model.loadedSettings = loaded.initial
            error = nil
            reviewMessage = nil
        } catch { document = nil; draft = nil; model.loadedSettings = nil; self.error = error.localizedDescription }
    }

    private func personLabel(_ person: WatchedTarget, index: Int) -> String {
        let name = person.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty || name.range(of: #"(?i)[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"#, options: .regularExpression) != nil {
            return "Unnamed person \(index + 1)"
        }
        return name
    }
}

struct SettingsFields: View {
    @Binding var draft: SettingsDraft
    let mode: InterfaceMode
    let contentWidth: CGFloat
    private let choices = [("chat", "Chat"), ("snap", "Snap"), ("calling", "Calling"), ("missed_call", "Missed call")]
    private let shortcutFields = [("sender", "Sender name"), ("activity", "Type of activity"), ("time", "Time")]
    var body: some View {
        Section(mode == .simple ? "Automatic actions" : "Automation trigger") {
            if mode == .advanced {
                Toggle("Enabled", isOn: $draft.triggerEnabled)
                Toggle("Dry run", isOn: $draft.triggerDryRun)
            } else if !draft.triggerEnabled || draft.triggerDryRun || !draft.script.isEmpty {
                Text("Automatic actions are \(draft.triggerEnabled ? "on" : "off")\(draft.triggerDryRun ? "; test mode is on" : "")\(draft.script.isEmpty ? "" : "; a script is configured"). Change these in Advanced.")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: max(0, contentWidth - 180), alignment: .leading)
            }
            ForEach(choices, id: \.0) { type, label in
                Toggle(label, isOn: Binding(get: { draft.eventTypes.contains(type) }, set: { enabled in
                    if enabled && !draft.eventTypes.contains(type) { draft.eventTypes.append(type) }
                    if !enabled { draft.eventTypes.removeAll { $0 == type } }
                }))
            }
            if draft.eventTypes.contains("typing") || draft.eventTypes.contains("unrecognized") {
                Text(mode == .simple ? "Other activity types are enabled and will stay enabled. Review details in Advanced." :
                     "Typing or unrecognized triggers are already enabled and will be preserved. Change these in the config file if needed.")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: max(0, contentWidth - 180), alignment: .leading)
            }
            TextField("Shortcut name", text: $draft.shortcut)
            if mode == .advanced {
                TextField("Script path (absolute)", text: $draft.script)
                TextField("Cooldown (seconds)", text: $draft.triggerCooldown)
                TextField("Timeout (seconds)", text: $draft.triggerTimeout)
            }
        }
        Section("Shortcut input") {
            Text("Choose details to send to your Shortcut on this Mac. With nothing selected, no input is sent.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: max(0, contentWidth - 180), alignment: .leading)
            ForEach(shortcutFields, id: \.0) { field, label in
                Toggle(label, isOn: Binding(get: { draft.shortcutInputFields.contains(field) }, set: { enabled in
                    if enabled && !draft.shortcutInputFields.contains(field) { draft.shortcutInputFields.append(field) }
                    if !enabled { draft.shortcutInputFields.removeAll { $0 == field } }
                }))
            }
            Text("The name comes from a notification and may not identify the person. Message text is never included. Your Shortcut controls what it does with these details.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: max(0, contentWidth - 180), alignment: .leading)
            if !draft.shortcutInputFields.isEmpty {
                Text("If monitoring is already installed, use Preview runtime update in Advanced Diagnostics before applying.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: max(0, contentWidth - 180), alignment: .leading)
                Text("Example: " + shortcutFields.filter { draft.shortcutInputFields.contains($0.0) }.map {
                    switch $0.0 {
                    case "sender": return "Sender name: Avery"
                    case "activity": return "Type of activity: Snap"
                    default: return "Time: 2026-01-01T12:00:00Z"
                    }
                }.joined(separator: " · "))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: max(0, contentWidth - 180), alignment: .leading)
                Text(mode == .simple ?
                     "In Shortcuts, use Get Dictionary from Input, then Get Dictionary Value with sender, activity, or time. The name may be missing." :
                     "Shortcut Input is JSON text. Use Get Dictionary from Input, then Get Dictionary Value with sender, activity, or time. A missing name is omitted.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: max(0, contentWidth - 180), alignment: .leading)
            }
        }
        if mode == .advanced {
            Section("Monitoring alerts") {
                TextField("Gap threshold (seconds)", text: $draft.gap)
                Toggle("Alerts enabled", isOn: $draft.alertsEnabled)
                Toggle("Alerts dry run", isOn: $draft.alertsDryRun)
                TextField("Alert cooldown (seconds)", text: $draft.alertsCooldown)
                TextField("Alert timeout (seconds)", text: $draft.alertsTimeout)
            }
        }
    }
}
