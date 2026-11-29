import SwiftUI
import SnapCore

func contactDisplay(_ contact: Contact, among contacts: [Contact]) -> String {
    let matches = contacts.filter { $0.displayName.localizedCaseInsensitiveCompare(contact.displayName) == .orderedSame }
        .sorted { $0.handle < $1.handle }
    guard matches.count > 1, let index = matches.firstIndex(where: { $0.handle == contact.handle }) else {
        return contact.displayName
    }
    return "\(contact.displayName) (Contact \(index + 1))"
}

struct ContactsView: View {
    @EnvironmentObject private var model: AppModel
    let mode: InterfaceMode
    let chooseTarget: () -> Void
    @State private var duration = 10
    @State private var editorOpen = false
    @State private var editing: Contact?
    @State private var input = ""
    @State private var forgetContact: Contact?
    @State private var forgetAll = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("People").font(.largeTitle.bold())
                Text(mode == .simple ?
                     "Names are saved only on this Mac. A conversation signal is not proof of a person’s identity; group conversations can be confusing." :
                     "Names and UUID candidates are stored locally only. A candidate is not a verified contact ID; group conversations may be ambiguous. Message bodies are not added to contacts.")
                    .foregroundStyle(.secondary)
                Text(mode == .simple ?
                     "Finding people is off until you turn it on. It saves names it observes, then turns off automatically. It doesn’t change who is monitored." :
                     "Discovery is off by default. It records titles and candidates, including watched targets when a UUID match succeeds. Non-target events and raw captures are not recorded. It expires automatically.")
                    .foregroundStyle(.secondary)
                if model.fixtureMode {
                    Text("Fixture mode: contact changes and discovery are disabled.").foregroundStyle(.secondary)
                }
                if let error = model.contactsError {
                    Text(mode == .simple ? "People are unavailable. Review the details in Advanced." : error).foregroundStyle(.red)
                }
                ViewThatFits(in: .horizontal) {
                    HStack { discoveryControls }
                    VStack(alignment: .leading) { discoveryControls }
                }.disabled(model.busy || model.contactsLoading || model.fixtureMode || model.migrationBlocked)
                ViewThatFits(in: .horizontal) {
                    HStack { contactControls }
                    VStack(alignment: .leading) {
                        HStack { nicknameAndChoose }
                        HStack { forgetAndRefresh }
                    }
                }.disabled(model.busy || model.contactsLoading || model.fixtureMode || model.migrationBlocked)
                Text(mode == .simple ?
                     "Unselected people without a nickname are removed after 14 days. Selected and nicknamed people stay until forgotten. Forgetting doesn’t change who you watch or your actions." :
                     "Unselected, unnamed discoveries expire after 14 days. Selected and nicknamed entries remain until forgotten. Forgetting removes the contact and its local history labels, not configured targets or automation.")
                    .foregroundStyle(.secondary)
                if let contacts = model.contacts?.contacts {
                    if contacts.isEmpty { Text("No saved contacts.").foregroundStyle(.secondary) }
                    ForEach(contacts) { contact in
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(contactDisplay(contact, among: contacts)).font(.headline)
                                HStack {
                                    if contact.selected { Text(mode == .simple ? "Selected person" : "Configured target") }
                                    if let stamp = contact.lastSeen, let date = parseDate(stamp) {
                                        Text("Last seen \(date, style: .relative) ago")
                                    }
                                    Text("\(contact.count) observations")
                                }.font(.caption).foregroundStyle(.secondary)
                                if contact.multipleNames || contact.duplicateName {
                                    Text(contact.multipleNames && contact.duplicateName ?
                                         (mode == .simple ? "Several names and conversations overlap; check before selecting." : "Several names and candidates overlap; verify before selecting.") :
                                         contact.multipleNames ? (mode == .simple ? "Several names were seen for this conversation." : "Several titles were observed for this candidate.") :
                                         (mode == .simple ? "This name was seen for multiple conversations." : "This name was observed for multiple candidates."))
                                        .font(.caption).foregroundStyle(.orange)
                                }
                            }
                            Spacer()
                            Button("Rename…") { editing = contact; input = contact.displayName; editorOpen = true }
                                .accessibilityLabel("Rename \(contactDisplay(contact, among: contacts))")
                            Button("Forget…") { forgetContact = contact }
                                .accessibilityLabel("Forget \(contactDisplay(contact, among: contacts))")
                        }.padding(.vertical, 4).disabled(model.busy || model.contactsLoading || model.migrationBlocked)
                    }
                } else if model.contactsError == nil {
                    Text(model.fixtureMode ? "Contacts are unavailable in fixture mode." : "Loading contacts…")
                        .foregroundStyle(.secondary)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .sheet(isPresented: $editorOpen) {
            VStack(alignment: .leading, spacing: 12) {
                Text(editing == nil ? (mode == .simple ? "Nickname selected person" : "Nickname current target") : "Rename contact").font(.title2.bold())
                Text("The nickname stays on this Mac and overrides any observed title.").foregroundStyle(.secondary)
                TextField("Nickname", text: $input).textFieldStyle(.roundedBorder)
                HStack {
                    Button("Cancel") { input = ""; editorOpen = false }
                    Button("Save") {
                        let name = input
                        let handle = editing?.handle
                        input = ""
                        editorOpen = false
                        Task { await model.runContacts(handle == nil ? "nickname" : "rename", handle: handle, name: name) }
                    }.disabled(model.busy || model.contactsLoading || input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }.padding(24).frame(width: 440)
        }
        .alert("Forget contact?", isPresented: Binding(get: { forgetContact != nil }, set: { if !$0 { forgetContact = nil } })) {
            Button("Forget", role: .destructive) {
                let handle = forgetContact?.handle
                forgetContact = nil
                Task { await model.runContacts("forget", handle: handle) }
            }
            Button("Cancel", role: .cancel) { forgetContact = nil }
        } message: {
            Text(mode == .simple ? "Saved names and activity labels will be removed. Your watched people won’t change." :
                 "The stored names, candidate and local history labels will be removed. Configured targets are not changed.")
        }
        .alert("Forget all contacts?", isPresented: $forgetAll) {
            Button("Forget all", role: .destructive) { Task { await model.runContacts("forget-all") } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(mode == .simple ? "All saved names and activity labels will be removed. Your watched people won’t change." :
                 "All stored names, candidates and local history labels will be removed. Configured targets are not changed.")
        }
    }

    @ViewBuilder private var discoveryControls: some View {
        Picker(mode == .simple ? "Find people for" : "Discovery duration", selection: $duration) {
            Text("10 minutes").tag(10)
            Text("1 hour").tag(60)
            Text("24 hours").tag(1440)
        }.frame(width: 240)
        if model.discoveryActive {
            Button(mode == .simple ? "Stop finding people" : "Stop discovery") { Task { await model.runContacts("stop") } }
        } else {
            Button(mode == .simple ? "Find people" : "Start discovery") { Task { await model.runContacts("start", minutes: duration) } }
        }
    }

    @ViewBuilder private var contactControls: some View {
        nicknameAndChoose
        forgetAndRefresh
    }

    @ViewBuilder private var nicknameAndChoose: some View {
        Button(mode == .simple ? "Nickname selected person…" : "Nickname current target…") { editing = nil; input = ""; editorOpen = true }
            .disabled(model.loadedSettings?.targets.count != 1)
        Button(mode == .simple ? "Choose people…" : "Choose targets…", action: chooseTarget)
    }

    @ViewBuilder private var forgetAndRefresh: some View {
        Button("Forget all…") { forgetAll = true }
            .disabled(model.contacts?.contacts.isEmpty != false)
        Button("Refresh") { Task { await model.refreshContacts() } }
    }
}
