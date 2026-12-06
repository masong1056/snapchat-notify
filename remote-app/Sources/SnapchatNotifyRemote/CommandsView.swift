import AppKit
import RemoteCore
import SwiftUI

/// The form for adding one command. Used in setup and on the Commands tab.
struct CommandForm: View {
    @ObservedObject var model: RemoteModel
    var onSaved: () -> Void = {}
    @State private var label = ""
    @State private var events: Set<String> = ["chat", "snap"]
    @State private var person = ""
    @State private var kind = 0
    @State private var shortcut = ""
    @State private var programPath = ""
    @State private var programArguments = ""
    @State private var shell = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Name (for example “Flash the lights”)", text: $label).textFieldStyle(.roundedBorder)
            Text("Run when this happens").font(.caption).foregroundStyle(.secondary)
            HStack {
                ForEach(forwardableEvents, id: \.self) { event in
                    Toggle(eventTitle(event), isOn: Binding(get: { events.contains(event) },
                                                          set: { if $0 { events.insert(event) } else { events.remove(event) } }))
                }
            }
            if let people = model.status?.people, !people.isEmpty {
                Picker("From", selection: $person) {
                    Text("Anyone the server watches").tag("")
                    ForEach(people) { Text($0.label).tag($0.id) }
                }
            }
            Picker("What to run", selection: $kind) {
                Text("Shortcut").tag(0)
                Text("Program").tag(1)
                Text("Shell line").tag(2)
            }.pickerStyle(.segmented)
            switch kind {
            case 0:
                if model.shortcuts.isEmpty {
                    TextField("Shortcut name", text: $shortcut).textFieldStyle(.roundedBorder)
                } else {
                    Picker("Shortcut", selection: $shortcut) {
                        Text("Choose…").tag("")
                        ForEach(model.shortcuts, id: \.self) { Text($0).tag($0) }
                    }
                }
            case 1:
                HStack {
                    TextField("Full path to a program", text: $programPath).textFieldStyle(.roundedBorder)
                    Button("Choose…") { choose() }.buttonStyle(PillButtonStyle())
                }
                TextField("Extra arguments (separated by spaces, optional)", text: $programArguments).textFieldStyle(.roundedBorder)
            default:
                TextField("Shell line, e.g. say \"hello\"", text: $shell).textFieldStyle(.roundedBorder)
                Text("This runs with your user's permissions exactly as typed. Only add lines you wrote.").font(.caption).foregroundStyle(.secondary)
            }
            Button("Add command") { Task { await save() } }
                .buttonStyle(PillButtonStyle(primary: true)).disabled(model.busy != nil)
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { programPath = url.path }
    }

    private func save() async {
        let draftKind: CommandDraft.Kind
        switch kind {
        case 0: draftKind = .shortcut(shortcut)
        case 1: draftKind = .program(path: programPath, arguments: programArguments.split(separator: " ").map(String.init))
        default: draftKind = .shell(shell)
        }
        let draft = CommandDraft(label: label, events: Array(events), kind: draftKind, target: person)
        if await model.add(draft) {
            label = ""; shortcut = ""; programPath = ""; programArguments = ""; shell = ""
            model.notice = Notice(text: "Command added.", isError: false)
            onSaved()
        }
    }
}

struct CommandsEditorStep: View {
    @ObservedObject var model: RemoteModel
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Choose what to run").font(.title2.bold())
            Text("Add at least one command, or skip and add them later. Commands run on this Mac only.").foregroundStyle(.secondary)
            if !model.commands.isEmpty { Text("Added so far: \(model.commands.map(\.label).joined(separator: ", "))") }
            CommandForm(model: model)
        }
    }
}

struct CommandsPage: View {
    @ObservedObject var model: RemoteModel
    @State private var removing: RemoteCommand?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Surface {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Commands").font(.title3.bold())
                    if model.commands.isEmpty { Text("None yet.").foregroundStyle(.secondary) }
                    ForEach(model.commands) { command in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Toggle(command.label, isOn: Binding(get: { command.enabled }, set: { value in Task { await model.setEnabled(command, value) } }))
                                    .font(.headline)
                                Spacer()
                                Button("Test") { Task { await model.test(command) } }.buttonStyle(PillButtonStyle()).disabled(model.busy != nil)
                                Button("Remove") { removing = command }.buttonStyle(PillButtonStyle())
                            }
                            Text("\(command.eventTypes.map(eventTitle).joined(separator: ", ")) → \(describe(command))")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Divider()
                    }
                }
            }
            Surface {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Add a command").font(.title3.bold())
                    CommandForm(model: model)
                }
            }
        }
        .task { await model.refreshStatus(); await model.refreshShortcuts() }
        .confirmationDialog("Remove this command?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Remove", role: .destructive) { if let removing { Task { await model.remove(removing) } } }
        }
    }

    private func describe(_ command: RemoteCommand) -> String {
        switch command.mode {
        case "shortcut": return "Shortcut “\(command.detail)”"
        case "shell": return "Shell line"
        default: return command.detail
        }
    }
}
