import SwiftUI
import SnapCore

struct DashboardView: View {
    @EnvironmentObject private var model: AppModel
    let mode: InterfaceMode

    private var summary: OverviewPresentation {
        OverviewPresentation(status: model.status, hasRefreshed: model.refreshedAt != nil,
                             history: model.history, historyUnavailable: model.historyError != nil,
                             settings: model.loadedSettings, requiresAttention: model.overviewNeedsAttention)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Overview").font(.largeTitle.bold())
                    Text("A clear view of your monitoring and recent activity.")
                        .foregroundStyle(.secondary)
                }
                if mode == .simple {
                    simpleOverview
                } else {
                    advancedOverview
                }
            }
            .frame(maxWidth: 950, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    private var simpleOverview: some View {
        VStack(alignment: .leading, spacing: 14) {
            AppSurface {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(alignment: .top, spacing: 14) {
                        Image(systemName: summary.tone.symbol)
                            .font(.system(size: 28, weight: .semibold))
                            .foregroundStyle(summary.tone.color)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(summary.headline).font(.title2.bold())
                            Text(summary.explanation).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 24) { connectionDetails }
                        VStack(alignment: .leading, spacing: 9) { connectionDetails }
                    }
                    if model.status?.targetConfigured == true {
                        Text("Selected person: \(model.contacts?.contacts.first(where: \.selected)?.displayName ?? "Name unavailable")")
                            .font(.subheadline.weight(.medium))
                    }
                    Divider()
                    MonitoringControls()
                    if model.operationMessage != nil {
                        Text(model.operationNeedsAttention ? "The last action needs attention. Review details in Advanced." :
                             "Check the current status above for the last request.")
                            .foregroundStyle(.secondary)
                            .help("See Advanced for details.")
                    }
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 14) {
                    activitySurface.frame(minWidth: 260)
                    shortcutSurface.frame(minWidth: 260)
                }
                VStack(spacing: 14) {
                    activitySurface
                    shortcutSurface
                }
            }
        }
    }

    @ViewBuilder private var connectionDetails: some View {
        Label(summary.browser, systemImage: "network")
        Label(summary.snapchat, systemImage: "bubble.left")
        Label(summary.target, systemImage: "person")
    }

    private var activitySurface: some View {
        AppSurface {
            VStack(alignment: .leading, spacing: 8) {
                Label("Recent activity", systemImage: "clock").font(.headline)
                Text(summary.activity).font(.title3.weight(.semibold))
                if let date = summary.activityDate { Text(dateText(date)).font(.caption).foregroundStyle(.secondary) }
                Text("A conversation signal is not a verified person ID.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var shortcutSurface: some View {
        AppSurface {
            VStack(alignment: .leading, spacing: 8) {
                Label("Shortcut", systemImage: "bolt").font(.headline)
                Text(summary.shortcut).font(.title3.weight(.semibold))
                if let date = summary.shortcutDate { Text(dateText(date)).font(.caption).foregroundStyle(.secondary) }
                Text(summary.savedAutomation).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var advancedOverview: some View {
        VStack(alignment: .leading, spacing: 14) {
            AppSurface {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Monitoring controls").font(.headline)
                    MonitoringControls()
                    if let message = model.operationMessage { Text(message).foregroundStyle(.secondary) }
                    if let message = model.installationMessage { Text(message).foregroundStyle(.orange) }
                }
            }
            if let status = model.status {
                AppSurface {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Connection and recovery").font(.headline)
                        SignalRow(title: "Overall monitoring", signal: status.overall)
                        SignalRow(title: "Watcher", signal: status.watcher)
                        SignalRow(title: "Chrome connection", signal: status.chrome)
                        SignalRow(title: "Snapchat page", signal: status.page)
                        SignalRow(title: "Automatic recovery", signal: status.recovery)
                    }
                }
                AppSurface {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Recent checks").font(.headline)
                        Text("Signed in: Unknown   •   Event delivery: Unverified")
                        Text("\(model.selectedContactName) configured: \(status.targetConfigured.map { $0 ? "Yes" : "No" } ?? "Unknown")")
                        Text("Active gap: \(status.gapDuration == nil ? "None reported" : "\(durationText(status.gapDuration)) — \(status.gapReason)")")
                        Text("Last healthy: \(dateText(status.lastHealthyAt))")
                        Text("Last gap duration: \(durationText(status.lastGapDuration))")
                        Text("Last event: \(model.history?.lastEvent.map { "\($0.type.label) — \(dateText($0.observedAt))" } ?? "Unknown")")
                        Text("Last successful Shortcut: \(dateText(model.history?.lastShortcut))")
                        Text("Last heartbeat: \(dateText(status.updatedAt))")
                    }
                }
            } else {
                Text(model.refreshedAt == nil ? "Checking monitoring…" : "Status unavailable")
                    .foregroundStyle(.secondary)
            }
            if let error = model.historyError { Text(error).foregroundStyle(.red) }
            Text("A healthy monitor cannot prove notification delivery or sign-in.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
