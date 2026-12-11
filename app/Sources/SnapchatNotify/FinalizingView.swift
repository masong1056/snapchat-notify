import SwiftUI
import SnapCore

/// Full-window screen shown after an app update while the background helper is brought up to date. It replaces
/// the whole interface, so nothing else can be reached until it ends; Continue appears whenever the update
/// stops running (success closes it by itself).
struct FinalizingView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    let state: FinalizingState

    private var palette: VioletPalette { .forScheme(scheme) }

    private var title: String {
        switch state.phase {
        case .running: return "Finalizing update"
        case .finished: return "Update finished"
        case .failed: return "The update could not be finished"
        case .timedOut: return "Still working"
        }
    }

    private var symbol: String {
        switch state.phase {
        case .running: return "arrow.triangle.2.circlepath"
        case .finished: return "checkmark.circle.fill"
        case .failed, .timedOut: return "exclamationmark.triangle"
        }
    }

    private var percent: Int {
        // 100% is shown only for a finished, verified update.
        state.phase == .finished && state.fraction >= 1 ? 100 : min(99, Int((state.fraction * 100).rounded(.down)))
    }

    var body: some View {
        ZStack {
            Color(violetRGB: palette.canvas).ignoresSafeArea()
            AppSurface {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 10) {
                        Image(systemName: symbol)
                            .font(.title2)
                            .foregroundStyle(Color(violetRGB: state.phase == .finished ? palette.positive :
                                                    state.phase == .running ? palette.accent : palette.caution))
                            .accessibilityHidden(true)
                        Text(title).font(.title2.bold()).foregroundStyle(Color(violetRGB: palette.text))
                    }
                    if state.phase == .running {
                        Text(state.version.isEmpty ? "Snapchat Notify is finishing its update. This only takes a moment and you don't need to do anything."
                             : "Snapchat Notify \(state.version) is finishing its update. This only takes a moment and you don't need to do anything.")
                            .foregroundStyle(Color(violetRGB: palette.secondary))
                    }
                    ProgressView(value: state.fraction, total: 1)
                        .progressViewStyle(.linear)
                        .tint(Color(violetRGB: palette.accent))
                        .accessibilityLabel("Update progress")
                        .accessibilityValue("\(percent) percent, \(state.step)")
                    HStack {
                        Text(state.step).foregroundStyle(Color(violetRGB: palette.text))
                        Spacer()
                        Text("\(percent)%").monospacedDigit().foregroundStyle(Color(violetRGB: palette.secondary))
                    }
                    .font(.callout)
                    if !state.message.isEmpty {
                        Text(state.message)
                            .foregroundStyle(Color(violetRGB: palette.text))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if state.phase == .running {
                        Text("Please keep the app open. Quit is still available in the menu if you need it.")
                            .font(.caption).foregroundStyle(Color(violetRGB: palette.secondary))
                    }
                    if state.canContinue {
                        Button("Continue") { model.dismissFinalizing() }
                            .buttonStyle(VioletButtonStyle(primary: true))
                            .keyboardShortcut(.defaultAction)
                    }
                }
            }
            .frame(maxWidth: 520)
            .padding(32)
        }
        .accessibilityElement(children: .contain)
    }
}
