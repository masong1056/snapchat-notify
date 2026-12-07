import SwiftUI
import SnapCore

/// A Settings card: the same dark rounded surface as the Updates and Remove-data cards, with a yellow icon plate,
/// a headline and an optional right-hand note.
struct SettingsCard<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    let symbol: String
    var trailing: String?
    @ViewBuilder var content: Content

    var body: some View {
        let palette = VioletPalette.forScheme(scheme)
        AppSurface {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Image(systemName: symbol)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color(violetRGB: palette.accent))
                        .frame(width: 30, height: 30)
                        .background(Color(violetRGB: palette.raised), in: RoundedRectangle(cornerRadius: 9))
                        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(Color(violetRGB: palette.hairline), lineWidth: 1) }
                        .accessibilityHidden(true)
                    Text(title).font(.headline).foregroundStyle(Color(violetRGB: palette.text))
                    Spacer(minLength: 8)
                    if let trailing {
                        Text(trailing).font(.system(size: 12)).foregroundStyle(Color(violetRGB: palette.secondary))
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                content
            }
        }
    }
}

extension SettingsCard where Content == EmptyView {
    init(title: String, symbol: String, trailing: String? = nil) {
        self.init(title: title, symbol: symbol, trailing: trailing) { EmptyView() }
    }
}

/// A raised rounded panel nested inside a card (one action, one person).
struct SettingsInset<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @ViewBuilder var content: Content

    var body: some View {
        let palette = VioletPalette.forScheme(scheme)
        content
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(violetRGB: palette.raised), in: RoundedRectangle(cornerRadius: 16))
            .overlay {
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(Color(violetRGB: contrast == .increased ? palette.controlBorder : palette.hairline),
                                  lineWidth: contrast == .increased ? 2 : 1)
            }
    }
}

/// Small explanatory text. Orange-style notes use the palette's caution colour, errors its attention colour.
struct SettingsNote: View {
    enum Tone { case plain, caution, attention }
    @Environment(\.colorScheme) private var scheme
    let text: String
    var tone: Tone = .plain

    init(_ text: String, tone: Tone = .plain) {
        self.text = text
        self.tone = tone
    }

    var body: some View {
        let palette = VioletPalette.forScheme(scheme)
        let color: UInt32 = tone == .caution ? palette.caution : tone == .attention ? palette.attention : palette.secondary
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(Color(violetRGB: color))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A switch in the app's colours, with the label on the left and the switch on the right.
struct VioletToggleStyle: ToggleStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused

    func makeBody(configuration: Configuration) -> some View {
        let palette = VioletPalette.forScheme(scheme)
        let on = configuration.isOn
        return Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 12) {
                configuration.label
                    .foregroundStyle(Color(violetRGB: palette.text))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ZStack(alignment: on ? .trailing : .leading) {
                    Capsule()
                        .fill(Color(violetRGB: on ? palette.action : palette.surface))
                        .frame(width: 40, height: 24)
                        .overlay {
                            Capsule().strokeBorder(Color(violetRGB: focused ? palette.accent : palette.controlBorder),
                                                   lineWidth: focused ? 2 : 1)
                        }
                    Circle()
                        .fill(Color(violetRGB: on ? palette.onAction : palette.secondary))
                        .frame(width: 16, height: 16)
                        .padding(.horizontal, 4)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.5)
        .accessibilityValue(on ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }
}

/// A labelled text field with a rounded raised background and a yellow focus outline.
struct VioletField: View {
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focused: Bool
    let title: String
    @Binding var text: String
    var prompt = ""

    init(_ title: String, text: Binding<String>, prompt: String = "") {
        self.title = title
        self._text = text
        self.prompt = prompt
    }

    var body: some View {
        let palette = VioletPalette.forScheme(scheme)
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color(violetRGB: palette.secondary))
            TextField(title, text: $text, prompt: Text(prompt))
                .textFieldStyle(.plain)
                .labelsHidden()
                .focused($focused)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(violetRGB: palette.surface), in: RoundedRectangle(cornerRadius: 10))
                .overlay {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color(violetRGB: focused ? palette.accent : palette.controlBorder),
                                      lineWidth: focused ? 2 : 1)
                }
        }
    }
}

/// A caption above a pop-up menu (or other single control).
struct VioletLabeled<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    @ViewBuilder var content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        let palette = VioletPalette.forScheme(scheme)
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color(violetRGB: palette.secondary))
            content.labelsHidden().pickerStyle(.menu).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
