import Foundation

/// The colors a `ProfileTheme` is worked out from: buttons and bars, and the two
/// ends of the frame. A single color gives a frame in that color.
struct ThemePalette: Hashable, Sendable {
    let accent: String
    let frameTop: String?
    let frameBottom: String?

    init(_ accent: String, frame top: String? = nil, _ bottom: String? = nil) {
        self.accent = accent
        self.frameTop = top
        self.frameBottom = bottom
    }
}

/// The colors of the window and the panel. Profiles keep their own colors in
/// every theme, so that you can still tell them apart.
enum AppTheme: String, CaseIterable, Identifiable, Sendable {
    /// Follows the active profile.
    case profile
    case graphite, ocean, forest, sand, sunset, rose, lavender

    var id: Self { self }

    var name: String {
        switch self {
        case .profile: return "Profile Color"
        case .graphite: return "Graphite"
        case .ocean: return "Ocean"
        case .forest: return "Forest"
        case .sand: return "Sand"
        case .sunset: return "Sunset"
        case .rose: return "Rose"
        case .lavender: return "Lavender"
        }
    }

    /// Nil when the active profile decides.
    var palette: ThemePalette? {
        switch self {
        case .profile: return nil
        case .graphite: return ThemePalette("#6B7280", frame: "#8E8E93", "#7C8694")
        case .ocean: return ThemePalette("#2F7FD1", frame: "#2FB5B8", "#4A7BE0")
        case .forest: return ThemePalette("#3E8E5A", frame: "#9DB83F", "#2F9E78")
        case .sand: return ThemePalette("#B27B3E", frame: "#D9B23C", "#C97F52")
        case .sunset: return ThemePalette("#E5654B", frame: "#F0A83A", "#E0567A")
        case .rose: return ThemePalette("#D64F83", frame: "#E8737F", "#C062C9")
        case .lavender: return ThemePalette("#7A62D9", frame: "#BE72DC", "#6480EA")
        }
    }

    private static let key = "com.stigole.ClaudeProfileSwitcher.theme"

    /// One from a newer version is unknown here.
    init(savedIn settings: UserDefaults) {
        self = settings.string(forKey: Self.key).flatMap(AppTheme.init) ?? .profile
    }

    func save(in settings: UserDefaults) { settings.set(rawValue, forKey: Self.key) }
}
