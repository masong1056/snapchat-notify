import SwiftUI
import SnapCore

struct HelpTopic: Identifiable {
    let id: String
    let title: String
    let body: String
    var advancedOnly = false
}

enum HelpContent {
    static let topics: [HelpTopic] = [
        HelpTopic(id: "what", title: "What this app does",
                  body: "Snapchat Notify watches Snapchat Web in its own Chrome window for activity from the people you choose, and can run an Apple Shortcut you pick when it sees some. Everything stays on this Mac. Detection is best-effort: activity can be missed, and the app can’t confirm that you’re signed in."),
        HelpTopic(id: "status", title: "What the status means",
                  body: "“Recent checks look good” means the browser answered and the Snapchat page reported it was connected. It doesn’t prove you’re signed in, and it doesn’t guarantee that every activity or Shortcut run was delivered. “Needs attention” or “may be interrupted” means something stopped responding. Anything that happens during a gap isn’t recovered."),
        HelpTopic(id: "setup", title: "First-time setup",
                  body: "On a Mac with no earlier setup, the app guides you through four steps: review and set up, sign in to Snapchat, choose someone to watch, and optionally add a Shortcut. You sign in yourself in the Chrome window the app opens."),
        HelpTopic(id: "existing", title: "If a setup already exists",
                  body: "The app never treats an existing setup as new. A complete one is reused with its settings and history. If something is incomplete or unclear, the app changes nothing and explains what to do; it won’t start a second setup beside it."),
        HelpTopic(id: "signin", title: "Signing in",
                  body: "Choose Open Snapchat and sign in in the new Chrome window. If Snapchat signs you out later, detection can stop without the app knowing, so open Snapchat Web from the app to check."),
        HelpTopic(id: "people", title: "People",
                  body: "Choose Find people, then ask the person to send you something so they appear in the list. You can watch up to 10 people. Each action can run for everyone or for one person. If a notification could belong to more than one watched person, nothing runs."),
        HelpTopic(id: "uuid", title: "Adding a conversation signal by hand",
                  body: "In Advanced mode, People has “Add UUID candidate…”. A UUID is a conversation signal, not proof of who someone is, and you confirm it before it’s used.",
                  advancedOnly: true),
        HelpTopic(id: "shortcut", title: "Your actions",
                  body: "In Settings, add up to 10 actions. Each is an Apple Shortcut (pick it from the list, or type its name) or a script file on this Mac, and can run for everyone you watch or for one person. Every matching action runs. Once an action is added and on, it runs for real; there is no test mode or test button, and the app can’t verify that it will work, so try it yourself first. A script runs directly with no shell, only if you own it and others can’t change it, and with your own permissions, so only use scripts you trust. Sending the sender name (or activity type and time, for Shortcuts) is optional and off by default. Message text is never sent."),
        HelpTopic(id: "history", title: "Activity history and gaps",
                  body: "Each detection is kept on this Mac with its type, time and whether it matched a watched person, not the message text. A gap is a period when monitoring couldn’t see Snapchat, for example while the Mac slept or Chrome restarted. History is kept for 30 days by default."),
        HelpTopic(id: "unavailable", title: "If Chrome or monitoring isn’t working",
                  body: "Use Start or Restart in the app or the menu bar. If setup or an update was interrupted, use the recovery action the app offers and don’t start another copy. If the Snapchat page shows “Aw, Snap!” (error code 5), reload it or restart monitoring."),
        HelpTopic(id: "sleep", title: "Sleep and shutdown",
                  body: "Monitoring only runs while the Mac is awake and you’re logged in. While it sleeps, is shut down or logged out, nothing is watched and that time counts as a gap. The app doesn’t keep the Mac awake."),
        HelpTopic(id: "healthy", title: "Why “healthy” isn’t a guarantee",
                  body: "The app can see that the browser and page respond. It can’t see whether Snapchat delivers a notification, or whether your Shortcut finishes. Test with a cooperating contact and don’t rely on it for anything important."),
        HelpTopic(id: "uninstall", title: "Removing the app’s data",
                  body: "Settings has “Remove Snapchat Notify data”. It deletes the app’s files, people, history, and its separate Chrome profile (you’ll be signed out of Snapchat there). It leaves the app itself, your Shortcuts, regular Chrome and any older setup."),
        HelpTopic(id: "privacy", title: "Privacy",
                  body: "There’s no telemetry and the app sends none of your names, settings or Snapchat activity anywhere. The one connection it makes itself is the update check to GitHub, which you can turn off in Settings. The app is ad-hoc signed and not notarized by Apple, so macOS may need you to choose Open Anyway in Privacy & Security on first launch."),
        HelpTopic(id: "updates", title: "Updates",
                  body: "The app menu has “Check for Updates…” and Settings has a switch for automatic checks (on by default). The app always asks before installing. An update replaces the app, and from version 1.3.3 the new app also updates the background helper by itself on its first launch (with a backup and automatic rollback). If that fails, the Overview says so and Diagnostics has “Preview runtime update…” to retry. Updates are found only if the project’s GitHub releases are publicly reachable."),
        HelpTopic(id: "more", title: "More details",
                  body: "The full guide is the README.md file in the project folder, with more guides in its docs folder. They are also in the project’s GitHub repository (github.com/masong1056/snapchat-notify)."),
        HelpTopic(id: "where", title: "Where things are stored",
                  body: "App data is under ~/Library/Application Support/SnapchatNotify/. Outside it, the app keeps two background-service files in ~/Library/LaunchAgents, its preferences, and short-lived temporary files. Chrome and macOS may keep caches elsewhere. The README lists all of these. Advanced mode also has Diagnostics for detailed status.",
                  advancedOnly: true),
    ]

    static func topics(for mode: InterfaceMode) -> [HelpTopic] {
        topics.filter { mode == .advanced || !$0.advancedOnly }
    }
}

struct HelpView: View {
    @Environment(\.colorScheme) private var scheme
    @AppStorage(InterfaceNavigation.preferenceKey) private var modeValue = InterfaceMode.simple.rawValue

    var body: some View {
        let mode = InterfaceNavigation.mode(stored: modeValue)
        let palette = VioletPalette.forScheme(scheme)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Snapchat Notify Help").font(.title.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("A short summary. Detection is best-effort and can miss activity.")
                    .foregroundStyle(.secondary)
                ForEach(HelpContent.topics(for: mode)) { topic in
                    AppSurface {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(topic.title).font(.headline)
                                .foregroundStyle(Color(violetRGB: palette.accent))
                                .accessibilityAddTraits(.isHeader)
                            Text(topic.body).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .padding(24)
        }
        .frame(minWidth: 460, minHeight: 420)
    }
}
