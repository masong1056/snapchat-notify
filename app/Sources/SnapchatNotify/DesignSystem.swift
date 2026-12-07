import SwiftUI
import SnapCore

extension Color {
    init(violetRGB value: UInt32) {
        self.init(.sRGB, red: Double((value >> 16) & 0xFF) / 255,
                  green: Double((value >> 8) & 0xFF) / 255,
                  blue: Double(value & 0xFF) / 255, opacity: 1)
    }
}

extension VioletPalette {
    static func forScheme(_ scheme: ColorScheme) -> VioletPalette {
        scheme == .dark ? .dark : .light
    }
}

struct AppSurface<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @ViewBuilder var content: Content

    var body: some View {
        let palette = VioletPalette.forScheme(scheme)
        content
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(violetRGB: palette.surface), in: RoundedRectangle(cornerRadius: 22))
            .overlay {
                RoundedRectangle(cornerRadius: 22)
                    .strokeBorder(Color(violetRGB: contrast == .increased ? palette.controlBorder : palette.hairline),
                                  lineWidth: contrast == .increased ? 2 : 1)
            }
    }
}

extension OverviewTone {
    var symbol: String {
        switch self {
        case .checking: return "clock"
        case .good: return "checkmark"
        case .caution: return "exclamationmark"
        case .attention: return "exclamationmark.triangle"
        }
    }

    func color(in palette: VioletPalette) -> Color {
        switch self {
        case .checking: return Color(violetRGB: palette.accent)
        case .good: return Color(violetRGB: palette.positive)
        case .caution: return Color(violetRGB: palette.caution)
        case .attention: return Color(violetRGB: palette.attention)
        }
    }
}

struct VioletButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused
    @Environment(\.colorSchemeContrast) private var contrast
    var primary = false
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        let palette = VioletPalette.forScheme(scheme)
        let fill = !enabled ? palette.raised : primary ? palette.action :
            configuration.isPressed ? palette.selection : palette.raised
        let foreground = !enabled ? palette.secondary : primary ? palette.onAction : palette.text
        let border = primary && enabled ? palette.onAction : palette.controlBorder
        let focus = primary && enabled ? palette.onAction : palette.accent
        configuration.label
            .font(.system(size: compact ? 12 : 13, weight: .semibold))
            .foregroundStyle(Color(violetRGB: foreground))
            .padding(.horizontal, compact ? 11 : 15)
            .padding(.vertical, compact ? 5 : 8)
            .background(Color(violetRGB: fill), in: Capsule())
            .overlay {
                Capsule().strokeBorder(Color(violetRGB: focused ? focus : border),
                                       lineWidth: focused || contrast == .increased ? 2 : 1)
            }
            .contentShape(Capsule())
    }
}

struct VioletModeSelector: View {
    @Environment(\.colorScheme) private var scheme
    @Binding var selection: InterfaceMode

    var body: some View {
        let palette = VioletPalette.forScheme(scheme)
        HStack(spacing: 2) {
            ForEach(InterfaceMode.allCases, id: \.self) { mode in
                Button {
                    selection = mode
                } label: {
                    Text(mode.title).frame(maxWidth: .infinity)
                }
                .buttonStyle(VioletModeButtonStyle(selected: mode == selection))
                .accessibilityLabel("\(mode.title) mode")
                .accessibilityValue(mode == selection ? "Selected" : "Not selected")
                .accessibilityAddTraits(mode == selection ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Color(violetRGB: palette.raised), in: Capsule())
        .overlay { Capsule().strokeBorder(Color(violetRGB: palette.controlBorder), lineWidth: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Interface mode")
    }
}

private struct VioletModeButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isFocused) private var focused
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        let palette = VioletPalette.forScheme(scheme)
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Color(violetRGB: selected ? palette.onAction : palette.text))
            .padding(.vertical, 7)
            .background(Color(violetRGB: selected ? palette.action :
                                configuration.isPressed ? palette.selection : palette.raised), in: Capsule())
            .overlay {
                if focused {
                    Capsule().strokeBorder(Color(violetRGB: selected ? palette.onAction : palette.accent), lineWidth: 2)
                }
            }
            .contentShape(Capsule())
    }
}

struct StatusNotice<Actions: View>: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    let message: String
    let onDismiss: () -> Void
    @ViewBuilder var actions: Actions

    var body: some View {
        let palette = VioletPalette.forScheme(scheme)
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 12) { noticeLabel; actions; dismissButton }
            VStack(alignment: .leading, spacing: 10) {
                HStack { noticeLabel; dismissButton }
                HStack { actions }
            }
        }
        .buttonStyle(VioletButtonStyle())
        .padding(14)
        .background(Color(violetRGB: palette.raised), in: RoundedRectangle(cornerRadius: 18))
        .overlay {
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(Color(violetRGB: contrast == .increased ? palette.controlBorder : palette.hairline),
                              lineWidth: contrast == .increased ? 2 : 1)
        }
    }

    private var dismissButton: some View {
        Button(action: onDismiss) { Image(systemName: "xmark") }
            .accessibilityLabel("Dismiss notice")
    }

    private var noticeLabel: some View {
        let palette = VioletPalette.forScheme(scheme)
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(Color(violetRGB: palette.caution))
                .accessibilityHidden(true)
            Text(message).foregroundStyle(Color(violetRGB: palette.text))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
