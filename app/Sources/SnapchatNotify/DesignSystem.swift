import SwiftUI
import SnapCore

struct AppSurface<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 14)
                    .fill(Color(nsColor: .controlBackgroundColor))
            }
    }
}

extension OverviewTone {
    var symbol: String {
        switch self {
        case .checking: return "clock"
        case .good: return "checkmark.circle.fill"
        case .caution: return "exclamationmark.circle.fill"
        case .attention: return "exclamationmark.triangle.fill"
        }
    }
    var color: Color {
        switch self {
        case .checking: return .secondary
        case .good: return .green
        case .caution, .attention: return .orange
        }
    }
}

struct StatusNotice<Actions: View>: View {
    let message: String
    @ViewBuilder var actions: Actions

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 10) {
                noticeLabel
                actions
            }
            VStack(alignment: .leading, spacing: 8) {
                noticeLabel
                HStack { actions }
            }
        }
        .padding(12)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
    }

    private var noticeLabel: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text(message).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
