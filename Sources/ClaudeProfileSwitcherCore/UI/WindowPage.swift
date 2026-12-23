import Foundation

/// What the window shows next to the sidebar.
public enum WindowPage: Hashable, Sendable {
    case profile(UUID)
    case settings(SettingsSection)
}

public enum SettingsSection: String, CaseIterable, Sendable {
    case general, appearance, terminal, repair

    var title: String {
        switch self {
        case .general: return "General"
        case .appearance: return "Appearance"
        case .terminal: return "Terminal"
        case .repair: return "Diagnose & Repair"
        }
    }
}
