import SwiftUI
import SnapCore

struct GuidedSetupView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.colorScheme) private var scheme
    @State private var review = false
    @State private var selectedHandle = ""
    @State private var personToConfirm: Contact?
    @State private var personAdded = false
    @State private var restoreConfirmation = false
    @State private var personComplete = false
    @State private var shortcutName = ""
    @State private var shortcutAmbiguous = false
    @State private var shortcutLoading = false
    @State private var existingActionNeedsReview = false

    private var signingIn: Bool { !model.migrationBlocked && (model.setupAwaitingSignIn || model.profileAwaitingSignIn) }
    private var stage: GuidedSetupRouting.Stage {
        GuidedSetupRouting.stage(signingIn: signingIn, connectionChecked: model.setupConnectionChecked,
                                 personComplete: personComplete, finished: model.setupFinishedScreen)
    }
    private var step: Int {
        switch stage {
        case .welcome: return 1
        case .signIn: return 2
        case .person: return 3
        case .shortcut, .finished: return 4
        }
    }
    private var unavailable: Bool { model.busy || model.contactsLoading || model.fixtureMode || model.migrationBlocked }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Set up Snapchat Notify").font(.largeTitle.bold())
                Text("Step \(step) out of 4").font(.headline).foregroundStyle(.secondary)
                ProgressView(value: Double(step), total: 4)
                    .tint(Color(violetRGB: VioletPalette.forScheme(scheme).accent))
                if model.setupFinishedScreen {
                    finishedStep
                } else if model.setupRecovery && !signingIn {
                    Text("Continue your setup").font(.title2.bold())
                    Text("Setup was interrupted. Your existing files have been kept.")
                    Button("Continue setup") { Task { await model.runFreshSetup("resume") } }
                        .disabled(model.busy || model.fixtureMode)
                } else if stage == .shortcut {
                    shortcutStep
                } else if stage == .person {
                    personStep
                } else if stage == .signIn {
                    signInStep
                } else if review {
                    reviewStep
                } else {
                    welcomeStep
                }
                if model.busy { ProgressView("Please wait…") }
                if let message = model.setupCheckMessage {
                    Text(message).foregroundStyle(.orange)
                }
                if model.operationNeedsAttention && !model.setupConnectionChecked {
                    Text("We couldn't open Snapchat. Please try again.").foregroundStyle(.orange)
                }
                if let message = model.migrationMessage, !model.busy {
                    DisclosureGroup("Setup details") { Text(message).textSelection(.enabled) }
                }
            }
            .frame(maxWidth: 620, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(32)
        }
        .background(Color(violetRGB: VioletPalette.forScheme(scheme).canvas))
        .buttonStyle(VioletButtonStyle())
        .tint(Color(violetRGB: 0xFFFC00))
        .task {
            if signingIn && !model.fixtureMode { _ = await model.stopSetupDiscovery() }
        }
        .alert("Watch this person?", isPresented: Binding(
            get: { personToConfirm != nil }, set: { if !$0 { personToConfirm = nil } })) {
            Button("Add person") {
                guard let contact = personToConfirm else { return }
                personToConfirm = nil
                Task {
                    if await model.selectSetupPerson(contact) { personAdded = true }
                }
            }
            Button("Cancel", role: .cancel) { personToConfirm = nil }
        } message: {
            Text("Conversation signals are not proof of identity. Group conversations can be confusing. Check that you chose the right person.")
        }
        .alert("Restore the previous browser?", isPresented: $restoreConfirmation) {
            Button("Restore", role: .destructive) { Task { await model.runProfileSwitch("recover") } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Monitoring will briefly stop. Activity may be missed. Both browser setups will be kept.")
        }
    }

    private var welcomeStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Welcome").font(.title2.bold())
            Text("We'll help you connect Snapchat and choose someone to watch.")
            Text("Keep this Mac signed in and awake. Activity can still be missed.")
            Button("Continue") { review = true }
                .buttonStyle(VioletButtonStyle(primary: true)).disabled(model.busy || model.fixtureMode)
            Button("I already have a setup") { model.chooseCheckout() }
                .disabled(model.busy || model.fixtureMode)
        }
    }

    private var reviewStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Review your setup").font(.title2.bold())
            Text("We'll create private app files and a separate Chrome browser for Snapchat on this Mac, and start monitoring when you sign in to your Mac.")
            Text("Install Google Chrome first. You'll sign in to Snapchat yourself. We don't collect or copy passwords.")
            Text("macOS and Chrome may also store their usual settings, cache and temporary files.")
            HStack {
                Button("Back") { review = false }
                Button("Set up") { Task { await model.runFreshSetup("setup") } }
                    .buttonStyle(VioletButtonStyle(primary: true))
                    .disabled(model.busy || model.fixtureMode)
            }
        }
    }

    private var signInStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Sign in to Snapchat").font(.title2.bold())
            Text("Open Snapchat and sign in in the new Chrome window. Then return here.")
            Text("We can check the connection, but cannot independently verify your sign-in or that every activity is delivered.")
                .foregroundStyle(.secondary)
            Button("Open Snapchat") { Task { await model.runControl("open") } }.disabled(unavailable)
            Button("I signed in — check connection") { Task { await model.checkSetupConnection() } }
                .buttonStyle(VioletButtonStyle(primary: true)).disabled(unavailable)
            if model.profileAwaitingSignIn {
                Button("Restore previous browser…") { restoreConfirmation = true }.disabled(unavailable)
            }
        }
    }

    private var personStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            let contacts = model.contacts?.contacts ?? []
            let selected = personAdded || contacts.contains(where: \.selected) || model.status?.targetConfigured == true
            Text("Choose someone to watch").font(.title2.bold())
            Text("Choose the person whose Snapchat activity you want to notice.")
            AppSurface {
                VStack(alignment: .leading, spacing: 12) {
                    if selected {
                        Label("Someone is selected", systemImage: "checkmark.circle.fill").font(.headline)
                        Text("You can change your choice later in Settings.")
                    } else if model.discoveryActive {
                        Label("Waiting for activity", systemImage: "person.crop.circle.badge.clock").font(.headline)
                        Text("When the person sends something, their conversation may appear here. This can take a little while.")
                    } else {
                        Label("Let's find your person", systemImage: "person.crop.circle.badge.plus").font(.headline)
                        Text("Turn on finding, then wait for activity from them on Snapchat. Names found stay on this Mac. Finding stops after 10 minutes.")
                    }
                    if !selected {
                        if model.discoveryActive {
                            Button("Stop finding people") { Task { await model.runContacts("stop") } }.disabled(unavailable)
                        } else {
                            Button("Find people") { Task { await model.runContacts("start", minutes: 10) } }
                                .buttonStyle(VioletButtonStyle(primary: true)).disabled(unavailable)
                        }
                    }
                }
            }
            if !selected && !contacts.filter({ !$0.selected }).isEmpty {
                AppSurface {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("People found").font(.headline)
                        Picker("Person", selection: $selectedHandle) {
                            Text("Choose a person").tag("")
                            ForEach(contacts.filter { !$0.selected }) { contact in
                                Text(contactDisplay(contact, among: contacts)).tag(contact.handle)
                            }
                        }
                        Text("Names don't prove identity. Group conversations can be confusing.")
                            .foregroundStyle(.secondary)
                        Button("Choose this person…") {
                            personToConfirm = contacts.first(where: { $0.handle == selectedHandle })
                        }.disabled(unavailable || selectedHandle.isEmpty)
                    }
                }
            }
            if model.contactsError != nil || model.operationNeedsAttention {
                Text("We couldn't save or load people. Try again, or finish and review the details in Advanced.")
                    .foregroundStyle(.orange)
            }
            if !selected {
                Text("No one chosen yet? You can choose someone later, but watching won't start until you do.")
                    .foregroundStyle(.secondary)
            }
            Button(selected ? "Continue" : "Continue without a person") {
                Task { await continueToShortcut() }
            }.buttonStyle(VioletButtonStyle(primary: true)).disabled(unavailable)
        }
    }

    private func continueToShortcut() async {
        model.setupCheckMessage = nil
        guard await model.stopSetupDiscovery() else { return }
        do {
            guard let checkout = model.checkout else { throw SettingsError.validation }
            let draft = try SettingsStore(checkout: checkout).load().initial
            shortcutName = draft.primaryShortcut
            existingActionNeedsReview = !model.setupAwaitingSignIn &&
                (draft.hasScriptAction || draft.triggerDryRun || !draft.triggerEnabled)
            personComplete = true
        } catch {
            model.setupCheckMessage = "We couldn't load your settings. Try again."
        }
    }

    private var shortcutStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add a Shortcut").font(.title2.bold())
            Text("Optional: run an Apple Shortcut when the person you chose has matching Snapchat activity.")
            ShortcutPicker(name: $shortcutName, ambiguous: $shortcutAmbiguous, loading: $shortcutLoading)
            if model.setupAwaitingSignIn {
                Text("Saving turns on your Shortcut. It can run when matching activity from a chosen person is detected. If you haven't chosen anyone yet, it will wait until you do.")
                    .foregroundStyle(.secondary)
            } else {
                Text(existingActionNeedsReview ?
                     "Saving turns on this Shortcut for real and replaces any previously configured script. It can run when matching activity is detected." :
                     "Saving turns on this Shortcut for matching activity.")
                    .foregroundStyle(.secondary)
            }
            Button("Save Shortcut and continue") {
                Task {
                    if await model.saveSetupShortcut(shortcutName) { await model.finishGuidedSetup() }
                }
            }.buttonStyle(VioletButtonStyle(primary: true))
                .disabled(unavailable || shortcutLoading || shortcutAmbiguous || shortcutName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Skip for now") { Task { await model.finishGuidedSetup() } }.disabled(unavailable)
            Text("You can add or change a Shortcut later in Settings.")
                .foregroundStyle(.secondary)
        }
    }

    private var finishedStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 40))
                .foregroundStyle(Color(violetRGB: VioletPalette.forScheme(scheme).accent))
            Text("You're all set").font(.title.bold())
            if personAdded || (model.contacts?.contacts.contains(where: \.selected) == true) || model.status?.targetConfigured == true {
                Text("Your person is selected. Finding people is now off.")
            } else {
                Text("Finding people is now off. Add someone in People or Settings before watching can start.")
            }
            Text("We can't independently verify your Snapchat sign-in or guarantee that every activity is delivered.")
                .foregroundStyle(.secondary)
            Button("Open dashboard") { model.setupFinishedScreen = false }
                .buttonStyle(VioletButtonStyle(primary: true)).disabled(model.busy)
        }
    }
}
