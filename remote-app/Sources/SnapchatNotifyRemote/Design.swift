import SwiftUI
import SnapCore

extension Color {
    init(rgb value: UInt32) {
        self.init(.sRGB, red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255,
                  blue: Double(value & 0xFF) / 255, opacity: 1)
    }
}

extension VioletPalette {
    static func forScheme(_ scheme: ColorScheme) -> VioletPalette { scheme == .dark ? .dark : .light }
}

struct Surface<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @ViewBuilder var content: Content

    var body: some View {
        let palette = VioletPalette.forScheme(scheme)
        content
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(rgb: palette.surface), in: RoundedRectangle(cornerRadius: 22))
            .overlay {
                RoundedRectangle(cornerRadius: 22)
                    .strokeBorder(Color(rgb: contrast == .increased ? palette.controlBorder : palette.hairline),
                                  lineWidth: contrast == .increased ? 2 : 1)
            }
    }
}

struct PillButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused
    @Environment(\.colorSchemeContrast) private var contrast
    var primary = false

    func makeBody(configuration: Configuration) -> some View {
        let palette = VioletPalette.forScheme(scheme)
        let fill = !enabled ? palette.raised : primary ? palette.action : configuration.isPressed ? palette.selection : palette.raised
        let foreground = !enabled ? palette.secondary : primary ? palette.onAction : palette.text
        let border = primary && enabled ? palette.onAction : palette.controlBorder
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Color(rgb: foreground))
            .padding(.horizontal, 15)
            .padding(.vertical, 8)
            .background(Color(rgb: fill), in: Capsule())
            .overlay {
                Capsule().strokeBorder(Color(rgb: focused ? palette.accent : border), lineWidth: focused || contrast == .increased ? 2 : 1)
            }
            .contentShape(Capsule())
    }
}

extension View {
    /// The yellow canvas behind every screen.
    func remoteCanvas() -> some View { modifier(CanvasModifier()) }
}

private struct CanvasModifier: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        content.background(Color(rgb: VioletPalette.forScheme(scheme).canvas))
    }
}
