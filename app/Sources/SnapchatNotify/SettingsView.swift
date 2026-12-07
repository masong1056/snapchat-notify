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
        .disabled(model.busy || model.fixtureMode || model.migrationBlocked || model.checkout == nil)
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
        Button("Start") { Task { await model.runControl("start") } }.disabled(model.busy || model.fixtureMode || model.migrationBlocked || model.checkout == nil)
        Button("Stop…") {
            if confirm("Stop monitoring?", "Monitoring will stop for now and activity may be missed. It resumes when you start it or sign in to this Mac again.", "Stop") {
                Task { await model.runControl("stop") }
            }
        }.disabled(model.busy || model.fixtureMode || model.migrationBlocked || model.checkout == nil)
        Button("Restart…") {
            if confirm("Restart monitoring?", "Monitoring and the browser will restart; activity during the interruption may be missed.", "Restart") {
                Task { await model.runControl("restart") }
            }
        }.disabled(model.busy || model.fixtureMode || model.migrationBlocked || model.checkout == nil)
        Button("Open Snapchat Web") { Task { await model.runControl("open") } }.disabled(model.busy || model.fixtureMode || model.migrationBlocked || model.checkout == nil)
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
    @State private var confirmingPerson: Int?
    @State private var personToAdd: WatchedTarget?
    @State private var shortcutAmbiguous = false
    @State private var shortcutLoading = false

    @Environment(\.colorScheme) private var scheme

    var body: some View {
      let palette = VioletPalette.forScheme(scheme)
      GeometryReader { geometry in
        ScrollView {
          VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("YOUR SETTINGS").font(.system(size: 12, weight: .bold)).tracking(1)
                    .foregroundStyle(Color(violetRGB: palette.secondary))
                Text("Settings").font(.system(size: 30, weight: .bold))
                    .foregroundStyle(Color(violetRGB: palette.text))
                    .accessibilityAddTraits(.isHeader)
                Text("Choose what happens when someone you watch is active. Review changes before saving; monitoring briefly restarts.")
                    .foregroundStyle(Color(violetRGB: palette.secondary)).fixedSize(horizontal: false, vertical: true)
            }
            if let draft {
                SettingsCard(title: "Your setup", symbol: "slider.horizontal.3",
                             trailing: "\(draft.targets.filter { $0.enabled && $0.confirmed }.count) people selected\(document.map { $0.initial.targets != draft.targets } == true ? " (unsaved)" : "")")
            }
            if let error { SettingsNote(error, tone: .attention) }
            if let reviewMessage { SettingsNote(reviewMessage) }
            if let message = model.operationMessage {
                SettingsNote(mode == .simple ? (model.operationNeedsAttention ? "The last action needs attention." : "Check the current status for the last request.") : message)
            }
            if mode == .advanced, let diagnostic = model.settingsDiagnostic {
                Button("Copy diagnostic details") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(diagnostic, forType: .string)
                }.buttonStyle(VioletButtonStyle(compact: true))
            }
            if let document, draft != nil {
                peopleCard(document: document)
                SettingsFields(draft: Binding(get: { draft! }, set: { draft = $0 }),
                               shortcutAmbiguous: $shortcutAmbiguous, shortcutLoading: $shortcutLoading, original: document.initial,
                               mode: mode)
                HStack(spacing: 10) {
                    Button("Reload") {
                        if document.changes(draft!).isEmpty { load() } else { confirmReload = true }
                    }.buttonStyle(VioletButtonStyle())
                    Button("Review changes…") {
                        do {
                            let changes = try document.reviewChanges(draft!)
                            error = nil
                            reviewMessage = changes.isEmpty ? "No changes to review." : nil
                            showReview = !changes.isEmpty
                        } catch { reviewMessage = nil; self.error = error.localizedDescription }
                    }.buttonStyle(VioletButtonStyle(primary: true))
                    .disabled((shortcutAmbiguous || shortcutLoading) &&
                        (draft!.actions != document.initial.actions ||
                         draft!.triggerEnabled != document.initial.triggerEnabled ||
                         draft!.triggerDryRun != document.initial.triggerDryRun))
                }.disabled(model.busy || model.contactsLoading || model.migrationBlocked)
            } else {
                if error == nil {
                    SettingsNote(mode == .simple ? "Settings are unavailable until a setup is selected." :
                         "Settings are unavailable until a checkout is selected.")
                }
                Button("Reload settings") { load() }.buttonStyle(VioletButtonStyle()).disabled(model.busy)
            }
            UpdatesSection()
            UninstallSection()
          }
          .frame(maxWidth: 900, alignment: .leading)
          .frame(width: geometry.size.width, alignment: .leading)
        }
      }
        .task(id: model.checkout) { load() }
        .onChange(of: model.settingsRevision) { load() }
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
            }
            Button("Cancel", role: .cancel) { personToAdd = nil }
        } message: {
            Text("Confirm that you checked this conversation signal. It is not proof of a person’s identity. Changes take effect only after review and apply.")
        }
        .sheet(isPresented: $showReview) {
            if let document, let draft {
                let palette = VioletPalette.forScheme(scheme)
                VStack(alignment: .leading, spacing: 14) {
                    Text("Review changes").font(.system(size: 24, weight: .bold))
                        .foregroundStyle(Color(violetRGB: palette.text))
                    SettingsNote(mode == .simple ? "Monitoring briefly restarts. Activity during the interruption may be missed." :
                         "Applying restarts only the watcher. Events during the restart gap may be missed.")
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(document.changes(draft), id: \.field) { change in
                                SettingsInset {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(change.field).bold().foregroundStyle(Color(violetRGB: palette.accent))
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
                            }
                        }
                    }
                    HStack(spacing: 10) {
                        Button("Cancel") { showReview = false }.buttonStyle(VioletButtonStyle())
                        Button("Apply") {
                            showReview = false
                            Task { if await model.applySettings(document, draft: draft) { model.pendingSettings = nil; load() } }
                        }
                        .buttonStyle(VioletButtonStyle(primary: true))
                        .disabled(model.busy || model.contactsLoading || model.fixtureMode || model.migrationBlocked)
                    }
                    if model.fixtureMode { SettingsNote("Fixture mode: apply is disabled.") }
                }.padding(24).frame(width: 550, height: 420)
                .background(Color(violetRGB: palette.canvas))
            }
        }
    }

    @ViewBuilder private func peopleCard(document: ConfigDocument) -> some View {
        SettingsCard(title: "Watched people", symbol: "person.2.fill",
                     trailing: draft!.targets.isEmpty ? nil : "\(draft!.targets.count) of 10") {
            SettingsNote(mode == .simple ?
                 "People are matched using conversation signals, not verified identities. Group conversations may be confusing." :
                 "Each person uses a notification UUID candidate, not a verified contact ID. Group conversations may be ambiguous.")
            ForEach(draft!.targets.indices, id: \.self) { index in
                if let targets = draft?.targets, targets.indices.contains(index) {
                    let person = targets[index]
                    SettingsInset {
                        VStack(alignment: .leading, spacing: 10) {
                            Toggle(personLabel(person, index: index), isOn: Binding(
                                get: { draft?.targets.indices.contains(index) == true ? draft!.targets[index].enabled : false },
                                set: { value in
                                    if draft?.targets.indices.contains(index) == true { draft?.targets[index].enabled = value }
                                }))
                                .toggleStyle(VioletToggleStyle())
                            HStack(spacing: 8) {
                                if !person.confirmed {
                                    Text("Not confirmed").font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(Color(violetRGB: VioletPalette.forScheme(scheme).caution))
                                    Button("Confirm…") { confirmingPerson = index }
                                        .buttonStyle(VioletButtonStyle(compact: true))
                                        .disabled(UUID(uuidString: person.uuid) == nil)
                                }
                                Button("Remove") {
                                    if draft?.targets.indices.contains(index) == true { draft?.targets.remove(at: index) }
                                }
                                .buttonStyle(VioletButtonStyle(compact: true))
                                .accessibilityLabel("Remove \(personLabel(person, index: index))")
                            }
                        }
                    }
                }
            }
            if draft!.targets.isEmpty { SettingsNote("No people selected.") }
            if draft!.targets.contains(where: { $0.uuid.isEmpty && $0.handle == nil }) {
                SettingsNote("A name-only selection must be removed and re-added from observed people before changing this list.", tone: .caution)
            }
            HStack(alignment: .bottom, spacing: 8) {
                VioletLabeled("Add observed person") {
                    Picker("Add observed person", selection: $addHandle) {
                        Text("Choose a person").tag("")
                        ForEach((model.contacts?.contacts ?? []).filter { contact in
                            !contact.selected && !draft!.targets.contains(where: { $0.handle == contact.handle })
                        }) { contact in
                            Text(contactDisplay(contact, among: model.contacts?.contacts ?? [])).tag(contact.handle)
                        }
                    }
                }
                Button("Add person") {
                    if let contact = model.contacts?.contacts.first(where: { $0.handle == addHandle }) {
                        personToAdd = WatchedTarget(uuid: "", displayName: contact.displayName,
                            confirmed: true, handle: contact.handle)
                    }
                }
                .buttonStyle(VioletButtonStyle(primary: true))
                .disabled(addHandle.isEmpty || draft!.targets.count >= 10)
            }
            if draft!.targets != document.initial.targets {
                SettingsNote("Changes to watched people are not applied yet.", tone: .caution)
                Button("Discard people changes") { draft!.targets = document.initial.targets }
                    .buttonStyle(VioletButtonStyle(compact: true))
            }
            SettingsNote("Find people in People. Up to 10 can be selected. Actions can run for everyone or for one person.")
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
        WatchedPeople.label(for: person, index: index)
    }
}

struct SettingsFields: View {
    @Binding var draft: SettingsDraft
    @Binding var shortcutAmbiguous: Bool
    @Binding var shortcutLoading: Bool
    let original: SettingsDraft
    let mode: InterfaceMode
    private let choices = [("chat", "Chat"), ("snap", "Snap"), ("calling", "Calling"), ("missed_call", "Missed call")]
    var body: some View {
        ActionsEditor(draft: $draft, shortcutAmbiguous: $shortcutAmbiguous, shortcutLoading: $shortcutLoading, mode: mode)
        SettingsCard(title: "Activity to watch", symbol: "bell.badge.fill") {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(choices, id: \.0) { type, label in
                    Toggle(label, isOn: Binding(get: { draft.eventTypes.contains(type) }, set: { enabled in
                        if enabled && !draft.eventTypes.contains(type) { draft.eventTypes.append(type) }
                        if !enabled { draft.eventTypes.removeAll { $0 == type } }
                    }))
                    .toggleStyle(VioletToggleStyle())
                }
            }
            if draft.eventTypes.contains("typing") || draft.eventTypes.contains("unrecognized") {
                SettingsNote(mode == .simple ? "Other activity types are enabled and will stay enabled. Review details in Advanced." :
                     "Typing or unrecognized triggers are already enabled and will be preserved. Change these in the config file if needed.",
                     tone: .caution)
            }
            if mode == .advanced {
                HStack(alignment: .top, spacing: 12) {
                    VioletField("Cooldown (seconds)", text: $draft.triggerCooldown)
                    VioletField("Timeout (seconds)", text: $draft.triggerTimeout)
                }
            }
        }
        if mode == .advanced {
            SettingsCard(title: "Monitoring alerts", symbol: "waveform.path.ecg") {
                VioletField("Gap threshold (seconds)", text: $draft.gap)
            }
        }
    }
}
