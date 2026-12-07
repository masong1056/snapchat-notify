import SwiftUI
import AppKit
import SnapCore

/// The list of things that run when someone you watch is active: Shortcuts and scripts.
struct ActionsEditor: View {
    @Binding var draft: SettingsDraft
    @Binding var shortcutAmbiguous: Bool
    @Binding var shortcutLoading: Bool
    let mode: InterfaceMode
    @Environment(\.colorScheme) private var scheme
    @State private var expanded: String?
    private let activityChoices = [("chat", "Chat"), ("snap", "Snap"), ("calling", "Calling"), ("missed_call", "Missed call")]
    private let shortcutFields = [("sender", "Sender name"), ("activity", "Type of activity"), ("time", "Time")]

    var body: some View {
        SettingsCard(title: "Actions", symbol: "bolt.fill",
                     trailing: draft.actions.isEmpty ? nil : "\(draft.actions.count) of \(TriggerAction.maximum)") {
            note("Each action is an Apple Shortcut or a script on this Mac. When someone you watch is active, every matching action runs. Actions are set up here only; nothing from Snapchat is ever typed into a command.")
            if draft.actions.isEmpty { note("No actions yet.") }
            ForEach($draft.actions) { $action in
                actionCard($action)
            }
            HStack(spacing: 10) {
                Button { add(.shortcut) } label: { Label("Add Shortcut", systemImage: "plus") }
                Button { add(.script) } label: { Label("Add script", systemImage: "plus") }
            }
            .buttonStyle(VioletButtonStyle())
            .disabled(draft.actions.count >= TriggerAction.maximum)
            if draft.actions.count >= TriggerAction.maximum {
                note("You can have up to \(TriggerAction.maximum) actions.")
            }
            if !draft.actions.isEmpty && (!draft.triggerEnabled || draft.triggerDryRun) {
                SettingsNote(draft.triggerDryRun && draft.triggerEnabled ?
                     "Test mode is on: actions are recorded but not run. Turn them on to run for real." :
                     "Actions are off. Turn them on to run them for real.", tone: .caution)
                Button("Turn on actions") {
                    draft.triggerEnabled = draft.actions.contains(where: \.enabled)
                    draft.triggerDryRun = false
                }
                .buttonStyle(VioletButtonStyle(primary: true))
                .disabled(!draft.actions.contains(where: \.enabled))
            } else if !draft.actions.isEmpty {
                note(draft.targets.contains(where: { $0.enabled && $0.confirmed }) ?
                     "Actions are on for matching activity." :
                     "Actions are on; they wait until a person is selected and confirmed.")
            }
            note("An action that runs too long is stopped after its time limit. If the same action is already running for a person, a new request for it is skipped.")
        }
    }

    private func note(_ text: String) -> some View {
        SettingsNote(text)
    }

    private func add(_ kind: TriggerAction.Kind) {
        let id = TriggerAction.newID(avoiding: draft.actions)
        draft.actions.append(TriggerAction(id: id, kind: kind))
        expanded = id
    }

    private func remove(_ id: String) {
        draft.actions.removeAll { $0.id == id }
        if expanded == id { expanded = nil }
    }

    @ViewBuilder private func actionCard(_ action: Binding<TriggerAction>) -> some View {
        let value = action.wrappedValue
        let open = expanded == value.id
        let palette = VioletPalette.forScheme(scheme)
        SettingsInset {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: value.kind == .shortcut ? "bolt.fill" : "terminal.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color(violetRGB: palette.accent))
                        .frame(width: 24, height: 24)
                        .background(Color(violetRGB: palette.surface), in: RoundedRectangle(cornerRadius: 7))
                        .accessibilityHidden(true)
                    Toggle(value.title.isEmpty ? (value.kind == .shortcut ? "New Shortcut action" : "New script action") : value.title,
                           isOn: action.enabled)
                        .toggleStyle(VioletToggleStyle())
                }
                Text(summary(value)).font(.system(size: 12)).foregroundStyle(Color(violetRGB: palette.secondary))
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button(open ? "Done" : "Edit") { expanded = open ? nil : value.id }
                        .buttonStyle(VioletButtonStyle(compact: true))
                    Button("Remove") { remove(value.id) }
                        .buttonStyle(VioletButtonStyle(compact: true))
                        .accessibilityLabel("Remove \(value.title.isEmpty ? "action" : value.title)")
                }
                if open {
                    Divider().overlay(Color(violetRGB: palette.hairline))
                    editor(action)
                }
            }
        }
    }

    private func summary(_ action: TriggerAction) -> String {
        let who = action.person.isEmpty ? "everyone you watch" : (draft.targets.first { $0.uuid.lowercased() == action.person }
            .map { WatchedPeople.label(for: $0, index: draft.targets.firstIndex(of: $0) ?? 0) } ?? "a person no longer listed")
        let when = action.eventTypes.map { $0.joined(separator: ", ") } ?? "main activity list"
        return "\(action.kind == .shortcut ? "Shortcut" : "Script") · \(who) · \(when)"
    }

    @ViewBuilder private func editor(_ action: Binding<TriggerAction>) -> some View {
        let kind = action.wrappedValue.kind
        VioletField("Name (shown in this list)", text: action.label)
        if kind == .shortcut {
            ShortcutPicker(name: action.shortcut, ambiguous: $shortcutAmbiguous, loading: $shortcutLoading)
        } else {
            HStack(alignment: .bottom, spacing: 8) {
                VioletField("Full path to the script file", text: action.script)
                Button("Choose…") { if let path = chooseScript() { action.wrappedValue.script = path } }
                    .buttonStyle(VioletButtonStyle(compact: true))
                    .padding(.bottom, 5)
            }
            if let warning = ScriptSafety.warning(for: action.wrappedValue.script) {
                SettingsNote(warning, tone: .caution)
            }
            note("The script is run directly, with no shell and no arguments. It must be a file you own, marked as runnable, that others cannot change. It gets only a few safe settings (such as the type of activity and the time) as environment variables, and message text is never included.")
        }
        VioletLabeled("Runs for") {
            Picker("Runs for", selection: action.person) {
                Text("Everyone you watch").tag("")
                ForEach(Array(draft.targets.enumerated()), id: \.offset) { index, person in
                    if !person.uuid.isEmpty { Text(WatchedPeople.label(for: person, index: index)).tag(person.uuid.lowercased()) }
                }
            }
        }
        note("People you have just added can be chosen after you save and apply them.")
        Toggle("Use the main list of activity", isOn: Binding(
            get: { action.wrappedValue.eventTypes == nil },
            set: { action.wrappedValue.eventTypes = $0 ? nil : draft.eventTypes }))
            .toggleStyle(VioletToggleStyle())
        if let types = action.wrappedValue.eventTypes {
            ForEach(activityChoices, id: \.0) { type, label in
                Toggle(label, isOn: Binding(get: { types.contains(type) }, set: { on in
                    var next = action.wrappedValue.eventTypes ?? []
                    if on && !next.contains(type) { next.append(type) }
                    if !on { next.removeAll { $0 == type } }
                    action.wrappedValue.eventTypes = next
                }))
                .toggleStyle(VioletToggleStyle())
            }
        }
        if kind == .shortcut {
            note("Details sent to this Shortcut on this Mac. With nothing selected, no input is sent. The name comes from a notification and may not identify the person.")
            ForEach(shortcutFields, id: \.0) { field, label in
                fieldToggle(action, field, label)
            }
            if !action.wrappedValue.inputFields.isEmpty {
                note("In Shortcuts, use Get Dictionary from Input, then Get Dictionary Value with sender, activity, or time. A missing name is omitted.")
            }
        } else {
            fieldToggle(action, "sender", "Pass the sender name in SNAP_SENDER")
            note("Off by default. The name comes from a notification and may not identify the person.")
        }
        if mode == .advanced {
            VioletField("Time limit in seconds (empty uses the main limit)", text: Binding(
                get: { action.wrappedValue.timeoutSeconds.map(String.init) ?? "" },
                set: { action.wrappedValue.timeoutSeconds = Int($0.trimmingCharacters(in: .whitespaces)) }))
        }
    }

    private func fieldToggle(_ action: Binding<TriggerAction>, _ field: String, _ label: String) -> some View {
        Toggle(label, isOn: Binding(get: { action.wrappedValue.inputFields.contains(field) }, set: { on in
            if on && !action.wrappedValue.inputFields.contains(field) { action.wrappedValue.inputFields.append(field) }
            if !on { action.wrappedValue.inputFields.removeAll { $0 == field } }
        }))
        .toggleStyle(VioletToggleStyle())
    }

    private func chooseScript() -> String? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose the script file to run."
        return panel.runModal() == .OK ? panel.url?.path : nil
    }
}
