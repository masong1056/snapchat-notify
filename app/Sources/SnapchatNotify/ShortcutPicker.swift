import SwiftUI
import SnapCore

struct ShortcutPicker: View {
    @Binding var name: String
    @Binding var ambiguous: Bool
    @Binding var loading: Bool
    @State private var choices: [ShortcutChoice] = []
    @State private var unavailable = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("Shortcut", selection: Binding(
                    get: { choices.contains(where: { $0.name == name && !$0.duplicate }) ? name : "" },
                    set: { if !$0.isEmpty { name = $0 } })) {
                    Text("Choose a Shortcut").tag("")
                    ForEach(choices) { choice in
                        Text(choice.duplicate ? "\(choice.name) (name needs attention)" : choice.name)
                            .tag(choice.name).disabled(choice.duplicate)
                    }
                }.disabled(loading || choices.isEmpty)
                Button("Refresh") { Task { await load() } }.disabled(loading)
            }
            if loading {
                Text("Finding Shortcuts…").foregroundStyle(.secondary)
            } else if unavailable {
                Text("Couldn't list Shortcuts. Type the name below.").foregroundStyle(.orange)
            } else if choices.isEmpty {
                Text("No Shortcuts found. You can type a name below.").foregroundStyle(.secondary)
            }
            if choices.contains(where: \.duplicate) {
                Text("Some Shortcut names are duplicated or have spaces at the ends. Give them unique names without end spaces before choosing one.")
                    .foregroundStyle(.orange)
            }
            TextField("Or type the exact Shortcut name", text: $name)
                .textFieldStyle(.roundedBorder)
            Text("We can't verify that a Shortcut will run.")
                .foregroundStyle(.secondary)
        }
        .task { await load() }
        .onChange(of: name) { updateAmbiguity() }
    }

    private func updateAmbiguity() {
        let normalized = name.trimmingCharacters(in: .whitespacesAndNewlines)
        ambiguous = choices.contains { $0.duplicate &&
            $0.name.trimmingCharacters(in: .whitespacesAndNewlines) == normalized }
    }

    @MainActor private func load() async {
        guard !loading else { return }
        loading = true
        let result = await Task.detached(priority: .userInitiated) {
            Result { try ShortcutCatalog().list() }
        }.value
        switch result {
        case .success(let found): choices = found; unavailable = false
        case .failure: choices = []; unavailable = true
        }
        updateAmbiguity()
        loading = false
    }
}
