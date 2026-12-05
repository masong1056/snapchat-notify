import SwiftUI
import SnapCore

struct DashboardView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    let mode: InterfaceMode

    private var palette: VioletPalette { .forScheme(scheme) }
    private var summary: OverviewPresentation {
        OverviewPresentation(status: model.status, hasRefreshed: model.refreshedAt != nil,
                             history: model.history, historyUnavailable: model.historyError != nil,
                             settings: model.loadedSettings, requiresAttention: model.overviewNeedsAttention)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 7) {
                    sectionLabel("YOUR MONITOR")
                    Text("Overview").font(.system(size: 30, weight: .bold))
                        .foregroundStyle(Color(violetRGB: palette.text))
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
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .top, spacing: 16) {
                    Image(systemName: summary.tone.symbol)
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(summary.tone.color(in: palette))
                        .frame(width: 46, height: 46)
                        .overlay { Circle().strokeBorder(summary.tone.color(in: palette), lineWidth: 3) }
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(summary.headline)
                            .font(.system(size: 27, weight: .bold))
                            .foregroundStyle(Color(violetRGB: palette.text))
                        Text(summary.explanation)
                            .font(.system(size: 14))
                            .foregroundStyle(Color(violetRGB: palette.secondary))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                MonitoringControls()
                if model.operationMessage != nil {
                    Text(model.operationNeedsAttention ? "The last action needs attention. Review details in Advanced." :
                         "Check the current status above for the last request.")
                        .font(.system(size: 12))
                        .foregroundStyle(Color(violetRGB: palette.secondary))
                        .help("See Advanced for details.")
                }
            }
            .padding(22)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 24)
                    .fill(LinearGradient(colors: [Color(violetRGB: palette.heroTop), Color(violetRGB: palette.surface)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 24)
                    .strokeBorder(Color(violetRGB: contrast == .increased ? palette.controlBorder : palette.hairline),
                                  lineWidth: contrast == .increased ? 2 : 1)
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 110), spacing: 12), count: 3),
                      alignment: .leading, spacing: 12) {
                connectionDetails
            }
            sectionLabel("RECENT ACTIVITY")
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 14) {
                    activitySurface.frame(minWidth: 235)
                    shortcutSurface.frame(minWidth: 235)
                }
                VStack(spacing: 14) {
                    activitySurface
                    shortcutSurface
                }
            }
        }
    }

    @ViewBuilder private var connectionDetails: some View {
        statChip("BROWSER", value: summary.browser)
        statChip("SNAPCHAT PAGE", value: summary.snapchat)
        statChip("PERSON", value: summary.target,
                 detail: model.status?.targetConfigured == true ?
                    WatchedPeople.overviewDetail(names: model.watchedPeopleNames) : nil)
    }

    private func sectionLabel(_ value: String) -> some View {
        Text(value).font(.system(size: 12, weight: .bold)).tracking(1)
            .foregroundStyle(Color(violetRGB: palette.secondary))
    }

    private func statChip(_ title: String, value: String, detail: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionLabel(title)
            Text(value).font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color(violetRGB: palette.text))
                .fixedSize(horizontal: false, vertical: true)
            if let detail {
                Text(detail).font(.system(size: 12))
                    .foregroundStyle(Color(violetRGB: palette.secondary))
                    .lineLimit(2)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 88, alignment: .topLeading)
        .background(Color(violetRGB: palette.raised), in: RoundedRectangle(cornerRadius: 18))
        .overlay {
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(Color(violetRGB: contrast == .increased ? palette.controlBorder : palette.hairline),
                              lineWidth: contrast == .increased ? 2 : 1)
        }
    }

    private var activitySurface: some View {
        AppSurface {
            VStack(alignment: .leading, spacing: 8) {
                Label("Activity", systemImage: "clock").font(.headline)
                    .foregroundStyle(Color(violetRGB: palette.accent))
                Text(summary.activity).font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color(violetRGB: palette.text))
                if let date = summary.activityDate {
                    Text(dateText(date)).font(.system(size: 12)).foregroundStyle(Color(violetRGB: palette.secondary))
                }
                Text("The conversation name may not identify the right person.")
                    .font(.system(size: 12)).foregroundStyle(Color(violetRGB: palette.secondary))
            }
        }
    }

    private var shortcutSurface: some View {
        AppSurface {
            VStack(alignment: .leading, spacing: 8) {
                Label("Shortcut", systemImage: "bolt").font(.headline)
                    .foregroundStyle(Color(violetRGB: palette.accent))
                Text(summary.shortcut).font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color(violetRGB: palette.text))
                if let date = summary.shortcutDate {
                    Text(dateText(date)).font(.system(size: 12)).foregroundStyle(Color(violetRGB: palette.secondary))
                }
                Text(summary.savedAutomation).font(.system(size: 12)).foregroundStyle(Color(violetRGB: palette.secondary))
            }
        }
    }

    private var advancedOverview: some View {
        VStack(alignment: .leading, spacing: 14) {
            AppSurface {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Monitoring controls").font(.headline)
                    MonitoringControls()
                    if let message = model.operationMessage { Text(message).foregroundStyle(Color(violetRGB: palette.secondary)) }
                    if let message = model.installationMessage { Text(message).foregroundStyle(Color(violetRGB: palette.caution)) }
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
                    .foregroundStyle(Color(violetRGB: palette.secondary))
            }
            if let error = model.historyError { Text(error).foregroundStyle(Color(violetRGB: palette.attention)) }
            Text("A healthy monitor cannot prove notification delivery or sign-in.")
                .font(.caption).foregroundStyle(Color(violetRGB: palette.secondary))
        }
        .foregroundStyle(Color(violetRGB: palette.text))
    }
}
