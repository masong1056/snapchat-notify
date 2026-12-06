import Foundation

public enum InterfaceMode: String, CaseIterable {
    case simple, advanced
    public var title: String { rawValue.capitalized }
}

public enum AppSection: String, CaseIterable, Identifiable {
    case dashboard, contacts, settings, history, diagnostics, remote
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .dashboard: return "Overview"
        case .contacts: return "People"
        case .settings: return "Settings"
        case .history: return "Activity"
        case .diagnostics: return "Diagnostics"
        case .remote: return "Remote Devices"
        }
    }
    public var symbol: String {
        switch self {
        case .dashboard: return "house"
        case .contacts: return "person.2"
        case .settings: return "slider.horizontal.3"
        case .history: return "clock"
        case .diagnostics: return "stethoscope"
        case .remote: return "antenna.radiowaves.left.and.right"
        }
    }
}

public enum AttentionDestination {
    case monitoring, recovery, settings, contacts, history

    public var section: AppSection {
        switch self {
        case .monitoring, .recovery: return .diagnostics
        case .settings: return .settings
        case .contacts: return .contacts
        case .history: return .history
        }
    }
}

public struct InterfaceNavigation {
    public static let preferenceKey = "interfaceMode"
    public static let explanationKey = "interfaceModeExplanationSeen"
    public static func mode(stored: String?) -> InterfaceMode {
        stored.flatMap(InterfaceMode.init(rawValue:)) ?? .simple
    }
    public static func sections(for mode: InterfaceMode) -> [AppSection] {
        switch mode {
        case .simple: return [.dashboard, .contacts, .settings]
        case .advanced: return AppSection.allCases
        }
    }
    public static func landing(_ section: AppSection, in mode: InterfaceMode) -> AppSection {
        sections(for: mode).contains(section) ? section : .dashboard
    }
    public static func attention(_ destination: AttentionDestination) -> (InterfaceMode, AppSection) {
        (.advanced, destination.section)
    }
    public static func navigate(to section: AppSection, in mode: InterfaceMode) -> (InterfaceMode, AppSection) {
        (sections(for: mode).contains(section) ? mode : .advanced, section)
    }
}
